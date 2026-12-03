import Foundation
import XCTest
@testable import Opus

final class LongTermPredictionTests: XCTestCase {
    func testVoicedPredictorsAgainstScalarReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "long-term-prediction", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 384)
        var seed: UInt32 = 42, sum = 0
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), blocks = try XCTUnwrap(Int(fields[1])), frame = try XCTUnwrap(Int(fields[2]))
            if frame == 0 { seed = 42; sum = 0 }
            let count = (20+5*blocks)*rate+5, period = rate*(3+frame%14)
            var signal = [Float]()
            for i in 0..<count {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Int(Int16(truncatingIfNeeded: seed >> 16))/(4+frame%16)
                let saw = 18000*(i%period)/period-9000
                signal.append(Float(noise+saw))
            }
            let lags = (0..<blocks).map { period+(frame+$0)%3-1 }
            let gains = (0..<blocks).map { Float(1+(frame+$0)%7) }
            let result = SILKLongTermPrediction.analyze(signal, rate: rate, lags: lags, previousLogGain: sum)
            let filtered = SILKLongTermPrediction.filtered(signal, rate: rate, order: rate == 16 ? 16 : 10,
                                                          lags: lags, gains: gains, coefficients: result.coefficients)
            let hash = filtered.reduce(UInt32(2166136261)) { ($0 ^ $1.bitPattern) &* 16777619 }
            XCTAssertEqual(result.periodicity, Int(fields[3]), String(row))
            XCTAssertEqual(result.sumLogGain, Int(fields[4]), String(row))
            XCTAssertEqual(Int(result.gainDB*128), Int(fields[5]), String(row))
            XCTAssertEqual(hash, UInt32(fields[6],radix: 16), String(row))
            XCTAssertEqual(result.indices, fields.dropFirst(7).compactMap { Int($0) }, String(row))
            sum = result.sumLogGain
        }
    }
}
