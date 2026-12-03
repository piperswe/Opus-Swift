// Adapted from celt/tests/test_unit_dft.c and test_unit_mdct.c. See LICENSE.
import Foundation
import XCTest
import OpusNeural
@testable import Opus

struct SeededRandom {
    var state: UInt32 = 42
    mutating func next() -> UInt32 {
        state = state &* 1664525 &+ 1013904223
        return state
    }
}

final class TransformsTests: XCTestCase {
    func testStandardTransformsAgainstScalarReference() throws {
        try compareTransforms(geometry: .standard,fixture: "float-transforms")
    }

    #if CustomModes
    func testCustomTransformsAgainstScalarReference() throws {
        for (rate,frame) in [(8000,80),(44100,256),(96000,960)] {
            try compareTransforms(geometry: .custom(rate: rate,frameSize: frame),fixture: "transforms-\(rate)-\(frame)")
        }
    }
    #endif

    private func compareTransforms(geometry: CELTGeometry,fixture: String) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixture,withExtension: "txt",subdirectory: "Fixtures"))
        let expected = try String(contentsOf: url,encoding: .utf8)
        var random = SeededRandom(), output = ""
        func sample() -> Float { Float(Int(random.next() >> 12)-524288) }
        func record(_ size: Int, _ name: String, _ values: [Float]) {
            let hash = values.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1.bitPattern)) &* 1099511628211 }
            output += String(format: "%d %@ %016llx\n",size,name,hash)
        }
        for transform in geometry.transforms {
            let n = transform.size/4
            let input = (0..<n).map { _ in ComplexPair(sample(),sample()) }
            for inverse in [false,true] {
                let spectrum = transform.fft.transform(input,inverse: inverse)
                record(n,inverse ? "ifft" : "fft",spectrum.flatMap { [$0.x,$0.y] })
            }
            let time = (0..<2*n+geometry.window.count).map { _ in sample() }
            let window = geometry.window
            record(n*4,"mdct",transform.forward(time,window: window))
            let bins = (0..<2*n).map { _ in sample() }, tail = (0..<window.count/2).map { _ in sample() }
            record(n*4,"imdct",transform.backward(bins,window: window,previous: tail))
        }
        XCTAssertEqual(output,expected)
    }

    func testDFT() throws {
        var rng = DemoRandom(seed: 1)
        #if CustomModes
        let sizes = [32, 128, 256, 36, 50, 60, 120, 240, 480]
        #else
        let sizes = [60, 120, 240, 480]
        #endif
        for n in sizes {
            for inverse in [false, true] {
                func sample() -> Int { (rng.next() % 32767 - 16384) * 32768 }
                #if FixedPoint
                let fft = try FixedFFT(size: n)
                let divisor = inverse ? n : 1
                let samples = (0..<n).map { _ in FixedComplex(sample()/divisor, sample()/divisor) }
                let input = samples.map { SIMD2(Double($0.x), Double($0.y)) }
                let output = fft.transform(samples, inverse: inverse).map { SIMD2(Double($0.x), Double($0.y)) }
                #else
                #if CustomModes
                let fft = try CELTFFT(size: n)
                #else
                let fft = try XCTUnwrap(CELTGeometry.standard.transforms.first { $0.fft.size == n }?.fft)
                #endif
                let divisor = Float(inverse ? n : 1)
                let samples = (0..<n).map { _ in ComplexPair(Float(sample())/divisor, Float(sample())/divisor) }
                let input = samples.map { SIMD2<Double>($0) }
                let output = fft.transform(samples, inverse: inverse).map { SIMD2<Double>($0) }
                #endif
                var error = 0.0, signal = 0.0
                for k in 0..<n {
                    var expected = SIMD2<Double>.zero
                    for t in 0..<n {
                        let phase = (inverse ? 2 : -2) * Double.pi * Double(k*t) / Double(n)
                        let a = input[t]
                        expected += SIMD2(a.x*cos(phase) - a.y*sin(phase), a.x*sin(phase) + a.y*cos(phase))
                    }
                    if !inverse { expected /= Double(n) }
                    let delta = expected - output[k]
                    signal += (expected * expected).sum()
                    error += (delta * delta).sum()
                }
                XCTAssertGreaterThanOrEqual(10 * log10(signal / error), 60, "N=\(n) inverse=\(inverse)")
            }
        }
    }

    func testMDCT() throws {
        var rng = DemoRandom(seed: 1)
        #if CustomModes
        let sizes = [32,256,512,1024,2048,36,40,60,120,240,480,960,1920]
        let standard = false
        #else
        let sizes = [240,480,960,1920]
        let standard = true
        #endif
        for n in sizes {
            for inverse in [false, true] {
                let raw = (0..<n).map { _ in (rng.next() % 32768 - 16384) * 32768 }
                #if FixedPoint
                let mdct = try FixedMDCT(size: n, standard: standard)
                let window = [Int](repeating: 32767, count: n/2)
                let samples = inverse ? raw.prefix(n/2).map { $0/n } : raw
                #else
                let mdct = try CELTMDCT(size: n, standard: standard)
                let window = [Float](repeating: 1, count: n/2)
                let samples = inverse ? raw.prefix(n/2).map { Float($0)/Float(n) } : raw.map(Float.init)
                #endif
                let input = samples.map(Double.init)
                var output: [Double]
                if inverse {
                    output = mdct.backward(samples, window: window, previous: Array(repeating: 0, count: n/4)).map(Double.init)
                    output += output[(n / 2)...].reversed()
                } else { output = mdct.forward(samples, window: window).map(Double.init) }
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
                XCTAssertGreaterThanOrEqual(10 * log10(signal / error), 60, "N=\(n) inverse=\(inverse)")
            }
        }
    }
}
