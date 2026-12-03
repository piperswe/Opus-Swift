import Foundation
import XCTest
@testable import Opus

final class PitchAnalysisTests: XCTestCase {
    func testPitchFilterAndUnvoicedOffsetAgainstReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "pitch-filter", withExtension: "txt", subdirectory: "Fixtures"))
        let cases = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(cases.count, 6)
        for row in cases {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), ms = try XCTUnwrap(Int(fields[1]))
            var seed: UInt32 = 42, hash: UInt32 = 2166136261
            for frame in 0..<88 {
                var input = [Float]()
                for i in 0..<(25+ms)*rate {
                    seed = seed &* 1664525 &+ 1013904223
                    var sample = Float(Int16(truncatingIfNeeded: seed >> 16))
                    if frame%4 == 0 { sample = 0 }
                    if frame%4 == 1 { sample = Float((i%73-36)*480) }
                    if frame%4 == 2 && (i/(2*rate))%2 == 1 { sample *= 0.03125 }
                    input.append(sample)
                }
                let result = SILKPitchAnalysis.filter(Array(input.prefix((22+ms)*rate)), rate: rate, complexity: frame%11)
                hash = (hash ^ result.gain.bitPattern) &* 16777619
                for x in result.residual { hash = (hash ^ x.bitPattern) &* 16777619 }
                let offset = SILKPitchAnalysis.unvoicedOffset(result.residual, rate: rate)
                hash = (hash ^ UInt32(offset)) &* 16777619
            }
            XCTAssertEqual(hash, UInt32(fields[2], radix: 16), String(row))
        }
    }
}
