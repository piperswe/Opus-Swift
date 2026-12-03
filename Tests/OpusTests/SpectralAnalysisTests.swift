import Foundation
import XCTest
@testable import Opus

final class SpectralAnalysisTests: XCTestCase {
    func testBurgCoefficientsResidualEnergyAndSpectralFrequencies() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "lpc-analysis", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 6)
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), blocks = try XCTUnwrap(Int(fields[1]))
            let order = rate == 16 ? 16 : 10
            var seed: UInt32 = 42, hash: UInt32 = 2166136261
            func mix(_ value: UInt32) { hash = (hash ^ value) &* 16777619 }
            for frame in 0..<128 {
                let input = (0..<(order+5*rate)*blocks).map { i -> Float in
                    seed = seed &* 1664525 &+ 1013904223
                    switch frame % 5 {
                    case 0: return 0
                    case 1: return Float((i%7-3)*4096)
                    default: return Float(Int16(truncatingIfNeeded: seed >> 16))
                    }
                }
                let (coefficients, residual) = SILKLinearPrediction.burg(
                    input, order: order, blocks: blocks, minimumInverseGain: frame%2 == 1 ? 0.01 : 0.0001)
                let frequencies = SILKLinearPrediction.spectralFrequencies(coefficients.map { Int(($0*65536).rounded(.toNearestOrEven)) })
                mix(residual.bitPattern)
                for (a, f) in zip(coefficients, frequencies) {
                    mix(a.bitPattern)
                    mix(UInt32(f))
                }
                let encoded = SILKSpectralQuantizer.quantize(frequencies, mu: 2100+5*frame, survivors: 1+frame%16, signalType: frame%3)
                mix(UInt32(encoded.cost))
                for index in [encoded.first]+encoded.residuals { mix(UInt32(truncatingIfNeeded: index)) }
                for value in encoded.frequencies { mix(UInt32(value)) }
            }
            XCTAssertEqual(hash, UInt32(fields[2], radix: 16), "\(rate) kHz, \(blocks) subframes")
        }
    }
}
