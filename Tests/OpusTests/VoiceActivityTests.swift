import Foundation
import XCTest
@testable import Opus

final class VoiceActivityTests: XCTestCase {
    func testScalarSpeechActivityTiltAndBandQuality() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "voice-activity",withExtension: "txt",subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count,6)
        for line in lines {
            let fields = line.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), duration = try XCTUnwrap(Int(fields[1]))
            var detector = SILKVoiceActivity(), seed: UInt32 = 42, hash: UInt32 = 2166136261
            for f in 0..<1200 {
                let pcm = (0..<rate*duration).map { _ -> Int in
                    seed = 1664525 &* seed &+ 1013904223
                    return f%19 < 4 ? 0 : Int(Int16(truncatingIfNeeded: seed >> 16)) >> (f%16)
                }
                let analysis = detector.analyze(pcm,rate: rate)
                for value in [analysis.activity,analysis.tilt]+analysis.quality {
                    hash = (hash ^ UInt32(truncatingIfNeeded: value)) &* 16777619
                }
            }
            XCTAssertEqual(hash,UInt32(fields[2],radix: 16),"\(rate) kHz, \(duration) ms")
        }
    }
}
