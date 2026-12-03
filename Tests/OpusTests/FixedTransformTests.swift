#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedTransformTests: XCTestCase {
    func testTimeFrequencyResolution() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-resolution", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let geometry = CELTGeometry.standard
        let energies = [Float](repeating: 0, count: 21)
        var seed: UInt32 = 42
        func draw() -> UInt32 {
            seed = seed &* 1664525 &+ 1013904223
            return seed
        }
        for lm in 0...3 {
            for frame in 0..<128 {
                let end = 13+frame%9, capacity = 30+frame*13%280
                let transient = frame%2 == 1
                var spectral = CELTSpectralAnalysis(logEnergy: energies, longEnergy: energies, previous: energies,
                    geometry: geometry, channels: 1, bands: 0..<end, lm: lm, capacity: capacity, depth: 16,
                    transient: transient, vbr: true, constrained: false)
                spectral.importance = (0..<end).map { _ in 13 + Int(draw()%196) }
                let spectrum = (0..<(120 << lm)).map { i -> Float in
                    var amplitude = Int(draw() >> 17)-16384
                    if frame%3 == 0 && i%4 != 0 { amplitude = 0 }
                    if frame%3 == 1 { amplitude = (i%7-3)*512 + (amplitude >> 6) }
                    return Float(amplitude >> 2)/16384
                }
                let result = spectral.resolution(spectrum, geometry: geometry, end: end, lm: lm, transient: transient,
                                                 estimate: Float(frame*157%16385)/16384, capacity: capacity)
                let bands = result.bands.map(String.init).joined()
                XCTAssertEqual("\(result.select) \(bands)", String(rows[lm*128+frame]), "lm \(lm), frame \(frame)")
            }
        }
        XCTAssertEqual(rows.count, 512)
    }

    func testTransientAnalysis() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-transient", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var seed: UInt32 = 42
        var row = 0
        for lm in 0...3 {
            let length = 120 + (120 << lm)
            for frame in 0..<96 {
                let input = (0..<(1+frame%2)).map { channel in
                    let onset = length*(1+(frame+channel*3)%7)/8
                    return (0..<length).map { i -> Float in
                        seed = 1664525 &* seed &+ 1013904223
                        var x = Int(seed >> 16)-32768
                        if frame%12 == 0 { x = 0 }
                        else if frame%12 == 1 { x = i == onset ? 32767 : 0 }
                        else if i < onset { x >>= (frame/2)%14 }
                        return Float(x) + Float(i%8)/8
                    }
                }
                for weak in [false, true] {
                    let result = CELTTransientAnalysis.measure(input, weak: weak)
                    let expected = rows[row].split(separator: " ").compactMap { Int($0) }
                    XCTAssertEqual([result.transient ? 1 : 0, Int(result.estimate*16384),
                                    result.channel, result.weakTransient ? 1 : 0], expected,
                                   "lm \(lm), frame \(frame), weak \(weak)")
                    row += 1
                }
            }
        }
        XCTAssertEqual(row, rows.count)
    }

    func testSpectralOnsetTruncatesMeanIncreaseToQ10() {
        let previous = [Float](repeating: 0, count: 42)
        var current = [Float](repeating: 1, count: 42)
        for delta in [35, 36] {
            current[2] = 1 + Float(delta)/1024
            XCTAssertEqual(CELTTransientAnalysis.spectralOnset(current: current, previous: previous,
                           bands: 0..<21, stride: 21, channels: 2), delta == 36)
        }
    }

    func testCoarseEnergyTrials() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-coarse-energy",withExtension: "txt",subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        var seed: UInt32 = 42, row = 0
        func draw() -> Int {
            seed = seed &* 1664525 &+ 1013904223
            return Int(seed%30500)
        }
        for lm in 0...3 {
            for frame in 0..<64 {
                let capacity = 1+(frame*17)%90, start = frame%5 == 0 ? 17 : 0
                var target = [Float](), old = [Float]()
                for _ in 0..<42 {
                    target.append(Float(draw()-20500)/1024)
                    old.append(Float(draw()-22000)/1024)
                }
                var trial = CoarseEnergy(coder: RangeEncoder(capacity: capacity),old: old,target: target,bands: start..<21,
                                         bandCount: 21,channels: 1+frame%2,lm: lm,budget: capacity*8,capacity: capacity,
                                         intra: (frame/2)%2 == 1,isLFE: frame%7 == 0)
                var hash: UInt32 = 2166136261
                for (energy,error) in zip(trial.energies,trial.error) {
                    hash = (hash ^ UInt32(UInt16(truncatingIfNeeded: Int(energy*1024)))) &* 16777619
                    hash = (hash ^ UInt32(UInt16(truncatingIfNeeded: Int(error*1024)))) &* 16777619
                }
                let range = trial.coder.range, tell = trial.coder.tellFractional
                trial.coder.finish()
                for byte in trial.coder.buffer { hash = (hash ^ UInt32(byte)) &* 16777619 }
                XCTAssertEqual("\(trial.penalty) \(range) \(tell) \(hash)",String(rows[row]),"lm \(lm), frame \(frame)")
                row += 1
            }
        }
        XCTAssertEqual(row,rows.count)
    }

    func testEncoderBandEnergiesAndNormalizedBins() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-band-energy",withExtension: "txt",subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        let geometry = CELTGeometry.standard
        var seed: UInt32 = 42, row = 0
        for lm in 0...3 {
            for frame in 0..<48 {
                let size = geometry.shortSize << lm
                let bins = (0..<size).map { _ -> Int in
                    seed = seed &* 1664525 &+ 1013904223
                    return frame.isMultiple(of: 12) ? 0 : Int(Int32(bitPattern: seed) >> (4+frame%27))
                }
                var output = [Float](repeating: 0,count: size), first = 0
                var hash: UInt32 = 2166136261
                for i in 0..<geometry.bands {
                    let range = (geometry.edges[i] << lm)..<(geometry.edges[i+1] << lm)
                    var amplitude = CELTFixedMath.bandAmplitude(bins[range],logWidth: geometry.logWidths[i],lm: lm)
                    if i == 0 { first = amplitude }
                    if frame%4 == 1 && i >= 2 { amplitude = max(1,min(amplitude,CELTFixedMath.q15(3,first))) }
                    let logarithm = Int(CELTFixedMath.bandLogAmplitude(amplitude,band: i)*1024)
                    hash = (hash ^ UInt32(amplitude)) &* 16777619
                    hash = (hash ^ UInt32(UInt16(truncatingIfNeeded: logarithm))) &* 16777619
                    output.replaceSubrange(range,with: CELTFixedMath.normalizedBand(bins[range],amplitude: amplitude))
                }
                for x in output { hash = (hash ^ UInt32(UInt16(truncatingIfNeeded: Int(x*16384)))) &* 16777619 }
                XCTAssertEqual(String(hash),String(rows[row]),"lm \(lm), frame \(frame)")
                row += 1
            }
        }
        XCTAssertEqual(row,rows.count)
    }

    func testFixedArithmetic() {
        typealias F = CELTFixedMath
        for i in 1...327670 {
            let error = abs(Double(F.reciprocal(i))*Double(i)/(32768*65526)-1)
            if error > 0.00025 { XCTFail("Reciprocal failed for " + String(i)); return }
        }
        var x = 1
        while x <= 1_000_000_000 {
            let expected = sqrt(Double(x)), actual = Double(F.squareRoot(x))
            XCTAssertTrue(abs(actual/expected-1) <= 0.0005 || abs(actual-expected) <= 2)
            x += 1+(x >> 10)
        }
        x = 8
        while x < 1073741824 {
            XCTAssertLessThanOrEqual(abs(log2(Double(x)/16384)-Double(F.log2(x))/1024), 0.003)
            if x < 65536 { XCTAssertLessThanOrEqual(abs(Double(x)-Double(F.exp2(F.log2(x)))/4)/16384, 0.004) }
            x += x >> 3
        }
        for value in -32768..<15360 {
            let actual = Double(F.exp2(value))/65536, power = Double(value)/1024
            if abs(power-log2(actual)) > 0.0002 && abs(exp2(power)-actual) > 0.00004 {
                XCTFail("Exponential failed for " + String(value)); return
            }
        }
        for i in stride(from: 1, through: 268435455, by: 127) {
            let log = F.integerLog(i), power = 1 << log
            if !(0..<31).contains(log) || i < power || (i >> 1) >= power { XCTFail("Invalid integer log"); return }
        }
    }

    func testIntegerTransformsAgainstLibopus() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fixed-transforms", withExtension: "txt", subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var random = SeededRandom()
        func sample() -> Int { Int(random.next() >> 12) - 524288 }
        func hash(_ values: [Int]) -> UInt64 {
            values.reduce(14695981039346656037) { ($0 ^ UInt64(UInt32(truncatingIfNeeded: $1))) &* 1099511628211 }
        }
        var row = 0
        func check(_ values: [Int]) throws {
            let fields = lines[row].split(separator: " ")
            XCTAssertEqual(hash(values), try XCTUnwrap(UInt64(fields[2], radix: 16)), String(lines[row]))
            row += 1
        }
        for n in [60, 120, 240, 480] {
            let fft = try FixedFFT(size: n)
            let input = (0..<n).map { _ in FixedComplex(sample(), sample()) }
            for inverse in [false, true] {
                try check(fft.transform(input, inverse: inverse).flatMap { [$0.x, $0.y] })
            }
            let mdct = try FixedMDCT(size: 4*n), window = CELTGeometry.standard.fixedWindow
            let time = (0..<2*n+120).map { _ in sample() }
            try check(mdct.forward(time, window: window))
            let bins = (0..<2*n).map { _ in sample() }, tail = (0..<60).map { _ in sample() }
            try check(mdct.backward(bins, window: window, previous: tail))
        }
        XCTAssertEqual(row, lines.count)
    }
}
#endif
