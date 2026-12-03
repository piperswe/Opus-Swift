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
            var seed: UInt32 = 42, hash: UInt32 = 2166136261, gainHash: UInt32 = 2166136261, quantHash: UInt32 = 2166136261
            var shapeHash: UInt32 = 2166136261, pulseHash: UInt32 = 2166136261
            var quantizer = SILKNoiseQuantizer()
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
                let gains = SILKNoiseGains.analyze(input, rate: rate, complexity: frame%11, bitrate: 3200+1000*frame,
                                                   cbr: frame%2 == 1, activity: (151*frame)%256,
                                                   bandQuality: [(1971*frame)%32768,(9023*frame)%32768],
                                                   predictionGain: result.gain, previousTilt: 0)
                gainHash = (gainHash ^ UInt32(gains.snr*128)) &* 16777619
                gainHash = (gainHash ^ gains.codingQuality.bitPattern) &* 16777619
                for gain in gains.gains { gainHash = (gainHash ^ gain.bitPattern) &* 16777619 }
                let order = rate == 16 ? 16 : 10, subframe = 5*rate
                var coefficients = [Float]()
                for j in 0..<order {
                    let magnitude = Float((j+frame)%7)/64
                    coefficients.append(j.isMultiple(of: 2) ? magnitude : -magnitude)
                }
                var analysis = [Float]()
                for (k, gain) in gains.gains.enumerated() {
                    let start = 20*rate-order+k*subframe, inverse = 1/gain
                    analysis += input[start..<start+subframe+order].map { $0*inverse }
                }
                let linear = SILKNoiseGains.residualGains(analysis, coefficients: [coefficients,coefficients], subframe: subframe, noise: gains)
                let quantized = SILKNoiseGains.quantize(linear, previous: frame%64, conditional: frame%2 == 1)
                for i in linear.indices {
                    quantHash = (quantHash ^ UInt32(linear[i])) &* 16777619
                    quantHash = (quantHash ^ UInt32(quantized.symbols[i])) &* 16777619
                    quantHash = (quantHash ^ quantized.steps[i].bitPattern) &* 16777619
                }
                quantHash = (quantHash ^ UInt32(quantized.last)) &* 16777619
                let shape = gains.shaping
                for k in shape.arQ13.indices {
                    for coefficient in shape.arQ13[k] {
                        shapeHash = (shapeHash ^ UInt32(truncatingIfNeeded: coefficient)) &* 16777619
                    }
                    shapeHash = (shapeHash ^ shape.tilt[k].bitPattern) &* 16777619
                    shapeHash = (shapeHash ^ UInt32(truncatingIfNeeded: shape.lfAR)) &* 16777619
                    shapeHash = (shapeHash ^ UInt32(truncatingIfNeeded: shape.lfMA)) &* 16777619
                }
                hash = (hash ^ result.gain.bitPattern) &* 16777619
                for x in result.residual { hash = (hash ^ x.bitPattern) &* 16777619 }
                let offset = SILKPitchAnalysis.unvoicedOffset(result.residual, rate: rate)
                let offsetQ10: Float = offset == 0 ? 100 : 240
                let lambda = Int(((shape.lambda+0.8*offsetQ10/1024)*1024).rounded(.toNearestOrEven))
                shapeHash = (shapeHash ^ UInt32(lambda)) &* 16777619
                let pcm = Array(input[20*rate..<(20+ms)*rate])
                let excitation = quantizer.quantize(pcm, gains: quantized.steps, coefficients: [coefficients,coefficients],
                                                shaping: shape, initialSeed: frame%4, offset: offset, extraLambda: 0)
                pulseHash = (pulseHash ^ UInt32(excitation.seed)) &* 16777619
                for pulse in excitation.pulses { pulseHash = (pulseHash ^ UInt32(truncatingIfNeeded: pulse)) &* 16777619 }
                hash = (hash ^ UInt32(offset)) &* 16777619
            }
            XCTAssertEqual(shapeHash, UInt32(fields[5], radix: 16), String(row))
            XCTAssertEqual(pulseHash, UInt32(fields[6], radix: 16), String(row))
            XCTAssertEqual(quantHash, UInt32(fields[4], radix: 16), String(row))
            XCTAssertEqual(gainHash, UInt32(fields[3], radix: 16), String(row))
            XCTAssertEqual(hash, UInt32(fields[2], radix: 16), String(row))
        }
    }
}
