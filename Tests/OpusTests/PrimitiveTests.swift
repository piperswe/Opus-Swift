// Adapted from upstream test_unit_types, test_unit_mathops, test_unit_rotation,
// test_unit_cwrs32 and test_unit_LPC_inv_pred_gain. See LICENSE.
import Foundation
import XCTest
import OpusNeural
@testable import Opus

final class PrimitiveTests: XCTestCase {
    func testTypes() {
        XCTAssertEqual((Int16(1) << 14) >> 14, 1)
        XCTAssertEqual(MemoryLayout<Int16>.size * 2, MemoryLayout<Int32>.size)
    }

    func testBandMath() {
        var checksum = 0, previous = 32767, least = 32767, most = 0
        for i in 64...16320 {
            let value = CELTMath.cosineQ15(i)
            checksum ^= value * i
            least = min(least, previous - value)
            most = max(most, previous - value)
            previous = value
        }
        XCTAssertEqual([checksum, least, most], [89408644,0,5])
        XCTAssertEqual([64,16320,8192].map(CELTMath.cosineQ15), [32767,200,23171])
        checksum = 0; previous = 15059; least = previous; most = 0
        for i in 64...8192 {
            let mid = CELTMath.cosineQ15(i), side = CELTMath.cosineQ15(16384-i)
            let value = CELTMath.log2Tangent(sine: mid, cosine: side)
            if value != -CELTMath.log2Tangent(sine: side, cosine: mid) { XCTFail("Symmetry"); return }
            checksum ^= value * i
            least = min(least, previous - value)
            most = max(most, previous - value)
            previous = value
        }
        XCTAssertEqual([checksum, least, most], [15821257,-2,61])
        XCTAssertEqual(CELTMath.log2Tangent(sine: 32767, cosine: 200), 15059)
        XCTAssertEqual(CELTMath.log2Tangent(sine: 30274, cosine: 12540), 2611)
        XCTAssertEqual(CELTMath.log2Tangent(sine: 23171, cosine: 23171), 0)
        var x: Float = 0.001
        while x < 1677700 {
            XCTAssertEqual(Double(CELTMath.log2(x)), log2(Double(x)), accuracy: 0.0009)
            x += x/8
        }
        x = -11
        while x < 24 {
            let result = CELTMath.exp2(x)
            if abs(Double(x) - log2(Double(result))) > 0.0002 || abs(x - CELTMath.log2(result)) > 0.001 {
                XCTFail("exp2/log2 at \(x)"); return
            }
            x += 0.0007
        }
        for i in 1...327670 where abs((1 / Float(i)) * Float(i) - 1) > 0.00025 { XCTFail("Reciprocal at \(i)"); return }
        var i = 1
        while i <= 1_000_000_000 {
            let root = Double(Float(i).squareRoot()), exact = sqrt(Double(i))
            if abs(root / exact - 1) > 0.0005 && abs(root - exact) > 2 { XCTFail("Square root"); return }
            i += 1 + (i >> 10)
        }
    }

    func testRotation() {
        var rng = DemoRandom(seed: 1)
        for (size, k) in [(15,3),(23,5),(50,3),(80,1)] {
            let input = (0..<size).map { _ in Float(Int(rng.next()%32767)-16384) }
            let energy = input.reduce(0.0) { $0 + Double($1) * Double($1) }
            var x = input
            func snr() -> Double {
                let error = zip(x,input).reduce(0.0) { $0 + pow(Double($1.0) - Double($1.1), 2) }
                return 20 * log10(energy / error)
            }
            rotatePulseVector(&x, inverse: false, blocks: 1, pulses: k, spread: .normal)
            XCTAssertLessThanOrEqual(snr(), 20)
            rotatePulseVector(&x, inverse: true, blocks: 1, pulses: k, spread: .normal)
            XCTAssertGreaterThanOrEqual(snr(), 60)
        }
    }

    func testCWRS() {
        let dimensions = [2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,18,20,22,24,26,28,30,32,36,40,44,48,52,56,60,64,72,80,88,96,104,112,120,128,144,160,176,192,208]
        let maxima = [128,128,128,128,88,52,36,26,22,18,16,15,13,12,12,11,10,9,9,8,8,7,7,7,7,6,6,6,6,6,5,5,5,5,5,5,4,4,4,4,4,4,4,4]
        let samples: UInt32 = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1" ? 20000 : 100
        for (n, limit) in zip(dimensions, maxima) {
            for pseudo in 1..<41 {
                let k = pseudo < 8 ? pseudo : (8 + (pseudo & 7)) << ((pseudo >> 3) - 1)
                if k > limit { break }
                let book = PulseCodebook(dimensions: n, pulses: k)
                // Select the nonzero coordinates, their signs, and a composition of k.
                var count: UInt64 = 0, coordinates: UInt64 = 1, compositions: UInt64 = 1
                for active in 1...min(n,k) {
                    coordinates = coordinates * UInt64(n-active+1) / UInt64(active)
                    if active > 1 { compositions = compositions * UInt64(k-active+1) / UInt64(active-1) }
                    count += (coordinates * compositions) << active
                }
                XCTAssertEqual(UInt64(book.count), count, "N=\(n), K=\(k)")
                let step = max(1, book.count / samples)
                for ordinal in stride(from: UInt64(0), to: UInt64(book.count), by: Int(step)) {
                    let vector = book.vector(at: UInt32(ordinal))
                    if vector.reduce(0, { $0 + abs($1) }) != k || book.index(of: vector) != ordinal {
                        XCTFail("CWRS N=\(n), K=\(k), index=\(ordinal)"); return
                    }
                }
            }
        }
    }

    func testLPCStability() {
        var rng = DemoRandom(seed: 0)
        let iterations = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1" ? 10000 : 100
        for _ in 0..<iterations {
            for order in stride(from: 2, through: 16, by: 2) {
                for shift in 0..<16 {
                    let coefficients = (0..<16).map { _ in Int16(truncatingIfNeeded: rng.next()) >> shift }.prefix(order)
                    let gain = SILKLinearPrediction.inverseGainQ30(coefficients)
                    guard gain != 0 else { continue }
                    XCTAssertLessThan(coefficients.reduce(0) { $0 + Int($1) }, 4096)
                    if coefficients.reduce(0, { $0 + abs(Int($1)) }) < 4096 { continue }
                    var history = [Double](repeating: 0, count: order)
                    history[0] = 1
                    for sample in 0..<10000 {
                        let next = zip(history,coefficients).reduce(0.0) { $0 + $1.0 * Double($1.1) } / 4096
                        if abs(next) >= 10000 || !next.isFinite { XCTFail("Unstable LPC accepted"); return }
                        for j in (1..<order).reversed() { history[j] = history[j-1] }
                        history[0] = next
                        if sample % 8 == 0 && history.reduce(0, { $0 + abs($1) }) < 0.00001 { break }
                    }
                }
            }
        }
    }
}
