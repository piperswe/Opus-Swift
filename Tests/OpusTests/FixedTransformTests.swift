#if FixedPoint
import Foundation
import XCTest
@testable import Opus

final class FixedTransformTests: XCTestCase {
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
