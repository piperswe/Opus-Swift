import Foundation
import XCTest
@testable import Opus

final class ResamplerTests: XCTestCase {
    func testEncoderRatePairsAgainstScalarReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "encoder-resampler",withExtension: "txt",subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count,15)
        for line in lines {
            let fields = line.split(separator: " ")
            let input = try XCTUnwrap(Int(fields[0])), output = try XCTUnwrap(Int(fields[1]))
            var sampler = SILKResampler(), seed: UInt32 = 42, hash: UInt32 = 2166136261
            for _ in 0..<8 {
                let pcm = (0..<20*input).map { _ -> Int in
                    seed = 1664525 &* seed &+ 1013904223
                    return Int(Int16(truncatingIfNeeded: seed >> 16))
                }
                let actual = sampler.process(pcm,from: input,to: output,encoding: true)
                XCTAssertEqual(actual.count,20*output)
                for x in actual { hash = (hash ^ UInt32(UInt16(truncatingIfNeeded: x))) &* 16777619 }
            }
            XCTAssertEqual(hash,UInt32(fields[2],radix: 16),"\(input) to \(output) kHz")
        }
    }
}
