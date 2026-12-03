#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedAllocationTests: XCTestCase {
    func testDynamicAllocation() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-dynalloc", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let geometry = CELTGeometry.standard
        var seed: UInt32 = 42
        func draw(_ modulus: UInt32) -> Int {
            seed = seed &* 1664525 &+ 1013904223
            return Int(seed % modulus)
        }
        func energy() -> Float { Float(draw(25000)-17000)/1024 }
        for lm in 0...3 {
            for frame in 0..<128 {
                let channels = 1+frame%2, end = 17+frame%5, start = frame%7 == 0 ? 14 : 0
                var target = [Float](), long = [Float](), previous = [Float]()
                for _ in 0..<42 {
                    target.append(energy())
                    long.append(energy())
                    previous.append(energy())
                }
                var surround = CELTSurroundMask(energy: Array(repeating: 0, count: 42), channels: channels, previousBands: 21)
                var leak = [UInt8]()
                for i in 0..<21 {
                    surround.boosts[i] = frame%4 == 0 ? Float(draw(3000))/1024 : 0
                    if i < 19 { leak.append(UInt8(draw(128))) }
                }
                let result = CELTSpectralAnalysis(logEnergy: target, longEnergy: long, previous: previous,
                    geometry: geometry, channels: channels, bands: start..<end, lm: lm,
                    capacity: 15+frame*23%220, depth: 8+frame%17, transient: (frame/2)%2 == 1,
                    vbr: (frame/4)%2 == 1, constrained: (frame/8)%2 == 1, leakage: frame%3 == 0 ? [] : leak,
                    surround: surround, isLFE: frame%13 == 0)
                var hash: UInt32 = 2166136261
                for i in start..<end {
                    hash = (hash ^ UInt32(truncatingIfNeeded: result.offsets[i])) &* 16777619
                    hash = (hash ^ UInt32(result.importance[i])) &* 16777619
                }
                for weight in result.spreadWeight { hash = (hash ^ UInt32(weight)) &* 16777619 }
                XCTAssertEqual("\(Int(result.maximumDepth*1024)) \(result.totalBoost) \(hash)",
                               String(rows[lm*128+frame]), "lm \(lm), frame \(frame)")
            }
        }
        XCTAssertEqual(rows.count, 512)
    }
}
#endif
