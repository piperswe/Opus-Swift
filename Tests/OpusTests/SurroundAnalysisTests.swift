import Foundation
import XCTest
@testable import Opus

final class SurroundAnalysisTests: XCTestCase {
    #if FixedPoint
    let prefix = "fixed-", scale: Float = 1024
    #else
    let prefix = "", scale: Float = 256
    #endif
    func testMaskingAcrossLayoutsAndFrameDurations() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: prefix+"surround-analysis",withExtension: "txt",subdirectory: "Fixtures"))
        let expected = try String(contentsOf: url,encoding: .utf8)
        var result = ""
        for channels in 3...8 {
            for rate in [8000,12000,16000,24000,48000] {
                var analysis = SurroundAnalysis(channels: channels)
                var seed: UInt32 = 42, hash: UInt32 = 2166136261
                for duration in [1,2,4,8,16,24,32,40,48] {
                    let frames = rate/400*duration
                    let pcm = (0..<frames*channels).map { i -> Float in
                        seed = seed &* 1664525 &+ 1013904223
                        return Float(Int16(truncatingIfNeeded: seed >> 16))/Float(32768*(1+i%channels))
                    }
                    for channel in analysis.measure(pcm,rate: rate) {
                        for mask in channel {
                            let quantized = Int32((mask*scale).rounded(.toNearestOrEven))
                            hash = (hash ^ UInt32(bitPattern: quantized)) &* 16777619
                        }
                    }
                }
                result += "\(channels) \(rate) \(hash)\n"
            }
        }
        XCTAssertEqual(result,expected)
    }
    func testSurroundEncoderAgainstScalarReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: prefix+"surround-packets",withExtension: "txt",subdirectory: "Fixtures"))
        let expected = try String(contentsOf: url,encoding: .utf8)
        var result = ""
        for channels in 3...8 {
            for vbr in [0,1] {
                for frames in [120,240,480,960] {
                    let layout = try OpusChannelLayout(channels: channels,mappingFamily: 1)
                    var encoder = try MultistreamEncoder(sampleRate: 48000,layout: layout,bitrate: 64000*channels)
                    encoder.variableBitrate = vbr != 0
                    encoder.constrainedVariableBitrate = true
                    var seed: UInt32 = 42
                    for frame in 0..<10 {
                        let pcm = (0..<frames*channels).map { i -> Int16 in
                            seed = seed &* 1664525 &+ 1013904223
                            return Int16(truncatingIfNeeded: seed >> 16)/Int16(1+i%channels)
                        }
                        let packet = try encoder.encode(pcm,maximumBytes: 8192)
                        let hash = packet.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
                        result += "\(channels) \(vbr) \(frames) \(frame) \(packet.count) \(hash) \(encoder.finalRange)\n"
                    }
                }
            }
        }
        XCTAssertEqual(result,expected)
    }
}
