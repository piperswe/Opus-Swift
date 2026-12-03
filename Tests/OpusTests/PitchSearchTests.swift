import Foundation
import XCTest
@testable import Opus

final class PitchSearchTests: XCTestCase {
    func testPitchContoursAgainstScalarReference() throws {
        try compare("pitch-search", fixed: false)
    }

    #if FixedPoint
    func testPitchContoursAgainstFixedReference() throws {
        try compare("fixed-silk-search", fixed: true)
    }
    #endif

    private func compare(_ resource: String, fixed: Bool) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: resource, withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 720)
        var time = 0, previous = 0
        var correlation: Float = 0
        var signal = [Float](), seed: UInt32 = 42
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), blocks = try XCTUnwrap(Int(fields[1]))
            let frame = try XCTUnwrap(Int(fields[2])), length = 5*rate*blocks
            let period = rate*(3+(frame/8)%14)
            if frame == 0 {
                previous = 0
                correlation = 0
                seed = 42
                time = 0
                signal = .init(repeating: 0,count: 20*rate)
            } else { signal.removeFirst(length) }
            for _ in 0..<length {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Int(Int16(truncatingIfNeeded: seed >> 16))
                let saw = 18000*(time%period)/period-9000
                let sample = frame%24 < 6 ? noise/2 : (frame%24 < 10 ? 0 : saw+noise/(8+frame%40))
                signal.append(Float(sample))
                time += 1
            }
            let result: SILKPitchSearch.Result
            #if FixedPoint
            if fixed {
                result = SILKFixedPitchSearch.search(signal.map(Int.init), rate: rate, blocks: blocks, complexity: frame%3,
                                                     previousLag: previous, previousCorrelationQ15: Int(correlation*32768),
                                                     firstThresholdQ16: (frame%3+5)*65536/8, finalThresholdQ13: (frame%7+5)*8192/20)
            } else {
                result = floatingSearch()
            }
            #else
            result = floatingSearch()
            #endif
            func floatingSearch() -> SILKPitchSearch.Result {
                SILKPitchSearch.search(signal, rate: rate, blocks: blocks, complexity: frame%3,
                                       previousLag: previous, previousCorrelation: correlation,
                                       firstThreshold: Float(frame%3+5)/8, finalThreshold: Float(frame%7+5)/20)
            }
            let expected = fields.dropFirst(7).compactMap { Int($0) }
            XCTAssertEqual(result.lags, expected, String(row))
            XCTAssertEqual(result.lagIndex, Int(fields[4]), String(row))
            XCTAssertEqual(result.contour, Int(fields[5]), String(row))
            if fixed {
                XCTAssertEqual(Int(result.correlation*32768), Int(fields[6]), String(row))
            } else {
                XCTAssertEqual(result.correlation.bitPattern, UInt32(fields[6],radix: 16), String(row))
            }
            previous = result.lags[blocks-1]
            correlation = result.correlation
        }
    }
}
