import Foundation
import XCTest
@testable import Opus

final class VoicedQuantizerTests: XCTestCase {
    func testVoicedPulsesAndHistoriesAgainstReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "voiced-quantizer", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 288)
        var quantizer = SILKNoiseQuantizer(), seed: UInt32 = 42
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), blocks = try XCTUnwrap(Int(fields[1])), frame = try XCTUnwrap(Int(fields[2]))
            if frame == 0 { quantizer = SILKNoiseQuantizer(); seed = 42 }
            let lanes = 1+frame%4, voiced = frame%7 != 0, interpolated = blocks == 4 && frame%2 == 1
            let gains = (0..<blocks).map { Float(176+((frame+$0)%7)*31) }
            let samples = (0..<5*rate*blocks).map { _ -> Float in
                seed = seed &* 1664525 &+ 1013904223
                return Float(Int(Int16(truncatingIfNeeded: seed >> 16))/4)
            }
            let lags = (0..<blocks).map { rate*(2+(frame/2)%15)+$0 }
            let pitch = SILKPitchSearch.Result(lags: lags)
            var ltp = SILKLongTermPrediction.Result()
            ltp.coefficients = .init(repeating: [0,0.125,0.625,0.125,0],count: blocks)
            let info = voiced ? SILKNoiseQuantizer.Voice(pitch: pitch, ltp: ltp, scaleIndex: frame%3) : nil
            let filters = [1024,-512]+Array(repeating: 0,count: 10)
            var shape = SILKNoiseGains.Shaping(arQ13: .init(repeating: filters,count: blocks),warpQ16: lanes == 1 ? 0 : rate*983,
                                               tilt: .init(repeating: -0.25,count: blocks),lfAR: 10240,lfMA: -12288,lambda: 1,states: lanes)
            shape.harmonic = .init(repeating: 0.25,count: blocks)
            var second: [Float] = [0.5,-0.125]
            second += Array(repeating: 0,count: (rate == 16 ? 16 : 10)-2)
            var first = second
            if interpolated { first[0] = 0.375 }
            let result = quantizer.quantize(samples,gains: gains,coefficients: [first,second],shaping: shape,initialSeed: frame%4,
                                            offset: frame%2,extraLambda: 0,voice: info,interpolated: interpolated)
            func hash<S: Sequence>(_ values: S) -> UInt32 where S.Element == UInt32 {
                values.reduce(2166136261) { ($0 ^ $1) &* 16777619 }
            }
            let state = quantizer.archive
            XCTAssertEqual(result.seed, Int(fields[3]), String(row))
            XCTAssertEqual(hash(result.pulses.map { UInt32(truncatingIfNeeded: $0) }),UInt32(fields[4],radix: 16), String(row))
            XCTAssertEqual(hash(state[(366-20*rate)..<366]),UInt32(fields[5],radix: 16), String(row))
            XCTAssertEqual(hash(state.suffix(20*rate)),UInt32(fields[6],radix: 16), String(row))
        }
    }
}
