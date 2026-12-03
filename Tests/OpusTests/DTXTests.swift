import Foundation
import XCTest
@testable import Opus

final class DTXTests: XCTestCase {
    #if !FixedPoint
    func testActivitySuppressionAndRefresh() throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "dtx", withExtension: "bin", subdirectory: "Fixtures"))
        let expected = [UInt8](try Data(contentsOf: file))
        var actual = [UInt8]()
        for rate in [8000,16000,48000] {
            for complexity in [0,10] {
                for channels in 1...2 {
                    for duration in [10,20] {
                        var encoder = try OpusEncoder(sampleRate: rate, channels: channels,
                                                      bitrate: 24000*channels, application: .voice)
                        try encoder.setComplexity(complexity)
                        encoder.variableBitrate = true
                        encoder.constrainedVariableBitrate = true
                        encoder.discontinuousTransmission = true
                        var seed: UInt32 = 42
                        for frame in 0..<100 {
                            let pcm = (0..<((rate*duration/1000)*channels)).map { _ -> Int16 in
                                seed = seed &* 1664525 &+ 1013904223
                                let noise = Int16(truncatingIfNeeded: seed >> 16)
                                if frame < 6 || frame >= 92 { return noise }
                                return frame < 55 ? 0 : noise/4000
                            }
                            let packet = try encoder.encode(pcm)
                            if packet.count == 1 { XCTAssertEqual(encoder.finalRange,0) }
                            actual.append((encoder.inDTX ? 2 : 0) + (packet.count == 1 ? 1 : 0))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(actual,expected)
    }
    #endif
}
