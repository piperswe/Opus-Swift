#if FixedPoint
import XCTest
@testable import Opus

final class FixedSILKPitchTests: XCTestCase {
    func testWhiteningAndOffsetAgainstFixedEncoder() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-silk-pitch", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 528)
        var seed: UInt32 = 42
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), ms = try XCTUnwrap(Int(fields[1])), frame = try XCTUnwrap(Int(fields[2]))
            if frame == 0 { seed = 42 }
            let samples = (0..<(25+ms)*rate).map { i in
                seed = 1664525 &* seed &+ 1013904223
                let sample = Int(Int16(truncatingIfNeeded: seed >> 16))
                switch frame%4 {
                case 0: return 0
                case 1: return (i%73-36)*480
                case 2 where !(i/(2*rate)).isMultiple(of: 2): return sample >> 5
                default: return sample
                }
            }
            let pitch = SILKFixedPitchAnalysis.filter(Array(samples.prefix((22+ms)*rate)), rate: rate, complexity: frame%11)
            let digest = pitch.residual.reduce(UInt32(2166136261)) { ($0 ^ UInt32(truncatingIfNeeded: $1)) &* 16777619 }
            XCTAssertEqual(pitch.gainQ16, Int(fields[3]), String(row))
            XCTAssertEqual(digest, UInt32(fields[4], radix: 16), String(row))
            XCTAssertEqual(SILKFixedPitchAnalysis.unvoicedOffset(pitch.residual, rate: rate), Int(fields[5]), String(row))
        }
    }
}
#endif
