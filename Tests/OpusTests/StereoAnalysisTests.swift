import Foundation
import XCTest
@testable import Opus

final class StereoAnalysisTests: XCTestCase {
    func testScalarStereoPredictionAndBitrateSplit() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "stereo-analysis", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 6)
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), ms = try XCTUnwrap(Int(fields[1]))
            var state = SILKStereoAnalysis(), seed: UInt32 = 42, hash: UInt32 = 2166136261
            func sample() -> Int {
                seed = seed &* 1664525 &+ 1013904223
                return Int(Int16(truncatingIfNeeded: seed >> 16))
            }
            func mix(_ value: Int) { hash = (hash ^ UInt32(truncatingIfNeeded: value)) &* 16777619 }
            for f in 0..<100 {
                var left = [Int](), right = [Int]()
                for _ in 0..<rate*ms {
                    let a = sample(), b = sample()
                    left.append(a)
                    right.append(f%4 == 0 ? a : (f%4 == 1 ? 0 : b))
                }
                let result = state.convert(left, right, rate: rate, bitrate: 8000+f%12*4500, activity: f*37%256, toMono: f%17 == 0)
                for (m,s) in zip(result.mid,result.side) { mix(m); mix(s) }
                mix(result.indices.joint)
                for i in 0..<2 { mix(result.indices.coarse[i]); mix(result.indices.fine[i]); mix(result.rates[i]) }
                mix(result.midOnly ? 1 : 0)
            }
            XCTAssertEqual(hash, UInt32(fields[2], radix: 16), "\(rate) kHz, \(ms) ms")
        }
    }
}
