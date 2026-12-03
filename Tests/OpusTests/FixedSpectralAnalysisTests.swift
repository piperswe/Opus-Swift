#if FixedPoint
import XCTest
@testable import Opus

final class FixedSpectralAnalysisTests: XCTestCase {
    func testBurgSpectralInterpolationAndGains() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-silk-spectrum", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 576)
        var seed: UInt32 = 42, previous = [Int]()
        func hash(_ values: [Int]) -> UInt32 {
            values.reduce(UInt32(2166136261)) { ($0 ^ UInt32(truncatingIfNeeded: $1)) &* 16777619 }
        }
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), blocks = try XCTUnwrap(Int(fields[1])), frame = try XCTUnwrap(Int(fields[2]))
            if frame == 0 { seed = 42 }
            let order = rate == 16 ? 16 : 10, length = 5*rate+order, period = 17+frame%41
            let signal = (0..<blocks*length).map { i in
                seed = 1664525 &* seed &+ 1013904223
                var sample = Int(Int16(truncatingIfNeeded: seed >> 16))
                if frame%3 == 1 { sample = (i%period)*32000/period-16000+sample/32 }
                return frame%12 == 0 ? 0 : sample >> (2+frame%11)
            }
            let minimum = 107374+(frame%7)*1500000
            let burg = SILKLinearPrediction.fixedBurg(signal, order: order, blocks: blocks, minimumGainQ30: minimum)
            XCTAssertEqual(hash(burg.coefficientsQ16), UInt32(fields[3], radix: 16), String(row))
            XCTAssertEqual(burg.energy, Int(fields[4]), String(row))
            XCTAssertEqual(burg.energyQ, Int(fields[5]), String(row))
            let (frequencies, factor) = SILKLinearPrediction.fixedSpectrum(signal, order: order, blocks: blocks, minimumGainQ30: minimum,
                                                                           previous: frame%16 == 0 ? [] : previous)
            previous = frequencies
            XCTAssertEqual(hash(frequencies), UInt32(fields[6], radix: 16), String(row))
            XCTAssertEqual(factor, Int(fields[7]), String(row))
            let lpc = SILKLinearPrediction.coefficients(frequencies)
            let local = (0..<blocks).map { 4+(frame+$0*3)%35 }, gains = (0..<blocks).map { 32768+(frame+1)*($0+1)*19931 }
            let adjusted = SILKLinearPrediction.fixedGains(signal, localGains: local, coefficientsQ12: [lpc,lpc.map { $0/2 }], gainsQ16: gains,
                                                          subframe: 5*rate, snrQ7: 128*(5+frame%35), predictionGainQ7: frame%2 == 1 ? frame*37 : nil)
            XCTAssertEqual(hash(adjusted), UInt32(fields[8], radix: 16), String(row))
        }
    }
}
#endif
