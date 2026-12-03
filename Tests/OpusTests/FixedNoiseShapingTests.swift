#if FixedPoint
import XCTest
@testable import Opus

final class FixedNoiseShapingTests: XCTestCase {
    func testFixedNoiseShapeAndGainControl() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-silk-shaping", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 660)
        var seed: UInt32 = 42, tilt: Float = 0, harmonic: Float = 0
        func hash(_ values: [Int]) -> UInt32 {
            values.reduce(UInt32(2166136261)) { ($0 ^ UInt32(truncatingIfNeeded: $1)) &* 16777619 }
        }
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), ms = try XCTUnwrap(Int(fields[1])), frame = try XCTUnwrap(Int(fields[2]))
            if frame == 0 { seed = 42; tilt = 0; harmonic = 0 }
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
            let lags = (0..<ms/5).map { rate*(4+(frame+$0)%12) }
            let pitch: SILKPitchSearch.Result? = frame%3 == 1 ? .init(lags: lags, correlation: Float(frame*239%32768)/32768) : nil
            let result = SILKFixedNoiseShape.analyze(samples, rate: rate, complexity: frame%11, bitrate: 3200+1000*frame, cbr: frame%2 == 1,
                                                     activity: 151*frame%256, bandQuality: [1971*frame%32768,9023*frame%32768],
                                                     predictionGainQ16: 65536+frame*15238, previousTilt: tilt, pitch: pitch, previousHarmonic: harmonic)
            tilt = result.finalTilt
            harmonic = result.finalHarmonic
            let shape = result.shaping, offset = try XCTUnwrap(Int(fields[10]))
            let lf = lags.indices.map { k in
                let ar = pitch == nil ? shape.lfAR : shape.voicedAR[k], ma = pitch == nil ? shape.lfMA : shape.voicedMA[k]
                return (ar << 16) | (ma & 65535)
            }
            let smooth = (0..<4).flatMap { [Int(shape.tilt[$0]*16384),Int(shape.harmonic[$0]*16384)] }
            let offsetQ10 = (pitch == nil ? [100,240] : [32,100])[offset]
            XCTAssertEqual(Int(result.codingQuality*16384), Int(fields[3]), String(row))
            XCTAssertEqual(hash(result.fixedGainsQ16), UInt32(fields[4], radix: 16), String(row))
            XCTAssertEqual(hash(shape.arQ13.flatMap { $0 }), UInt32(fields[5], radix: 16), String(row))
            XCTAssertEqual(hash(lf), UInt32(fields[6], radix: 16), String(row))
            XCTAssertEqual(hash(smooth), UInt32(fields[7], radix: 16), String(row))
            XCTAssertEqual(Int(tilt*65536), Int(fields[8]), String(row))
            XCTAssertEqual(Int(harmonic*65536), Int(fields[9]), String(row))
            XCTAssertEqual(Int(shape.lambda(for: offsetQ10)*1024), Int(fields[11]), String(row))
        }
    }
}
#endif
