// Adapted from celt/tests/test_unit_dft.c and test_unit_mdct.c. See LICENSE.
import Foundation
import XCTest
@testable import Opus

struct SeededRandom {
    var state: UInt32 = 42
    mutating func next() -> UInt32 {
        state = state &* 1664525 &+ 1013904223
        return state
    }
}

final class TransformsTests: XCTestCase {
    func testDFT() throws {
        var rng = SeededRandom()
        for n in [32, 128, 256, 36, 50, 60, 120, 240, 480] {
            let fft = try CELTFFT(size: n)
            for inverse in [false, true] {
                func sample() -> Float {
                    Float(Int(rng.next() % 32767) - 16384) * 32768 / Float(inverse ? n : 1)
                }
                let input = (0..<n).map { _ in ComplexPair(sample(), sample()) }
                let output = fft.transform(input, inverse: inverse)
                var error = 0.0, signal = 0.0
                for k in 0..<n {
                    var expected = SIMD2<Double>.zero
                    for t in 0..<n {
                        let phase = (inverse ? 2 : -2) * Double.pi * Double(k*t) / Double(n)
                        let a = SIMD2<Double>(input[t])
                        expected += SIMD2(a.x*cos(phase) - a.y*sin(phase), a.x*sin(phase) + a.y*cos(phase))
                    }
                    if !inverse { expected /= Double(n) }
                    let delta = expected - SIMD2<Double>(output[k])
                    signal += (expected * expected).sum()
                    error += (delta * delta).sum()
                }
                XCTAssertGreaterThan(10 * log10(signal / error), 60, "N=\(n) inverse=\(inverse)")
            }
        }
    }

    func testMDCT() throws {
        var rng = SeededRandom()
        for n in [32,256,512,1024,2048,36,40,60,120,240,480,960,1920] {
            let mdct = try CELTMDCT(size: n)
            let window = [Float](repeating: 1, count: n / 2)
            for inverse in [false, true] {
                let input = (0..<(inverse ? n/2 : n)).map { _ in
                    Float(Int(rng.next() % 32768) - 16384) * 32768 / Float(inverse ? n : 1)
                }
                var output: [Float]
                if inverse {
                    output = mdct.backward(input, window: window, previous: Array(repeating: 0, count: n/4))
                    output += output[(n / 2)...].reversed()
                } else { output = mdct.forward(input, window: window) }
                var signal = 0.0, error = 0.0
                for (bin, actual) in output.enumerated() {
                    var expected = 0.0
                    for k in input.indices {
                        let t = Double(inverse ? bin : k) + 0.5 + Double(n) * 0.25
                        let f = Double(inverse ? k : bin) + 0.5
                        expected += Double(input[k]) * cos(2 * Double.pi * t * f / Double(n))
                    }
                    if !inverse { expected /= Double(n/4) }
                    signal += expected * expected
                    error += pow(expected - Double(actual), 2)
                }
                XCTAssertGreaterThan(10 * log10(signal / error), 60, "N=\(n) inverse=\(inverse)")
            }
        }
    }
}
