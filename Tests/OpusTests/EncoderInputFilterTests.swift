import Foundation
import XCTest
@testable import Opus

final class EncoderInputFilterTests: XCTestCase {
    #if FixedPoint
    func testFloatInputUsesFixedCodecPrecision() throws {
        var float = try OpusEncoder(sampleRate: 48000,channels: 1,bitrate: 48000)
        var integer = float
        try float.setComplexity(0)
        try integer.setComplexity(0)
        let levels: [Float] = [0,0.49/32768,-0.5/32768,1.5/32768,-1.51/32768,0.73,-1.2,1.7]
        for frame in 0..<12 {
            let pcm = (0..<960).map { levels[($0+frame)%levels.count] }
            let quantized = pcm.map { Int16(clamping: Int(($0*32768).rounded(.toNearestOrEven))) }
            XCTAssertEqual(try float.encode(pcm),try integer.encode(quantized))
            XCTAssertEqual(float.finalRange,integer.finalRange)
        }
    }
    #endif

    func testReferenceSamplesAndFilterState() throws {
        #if FixedPoint
        let fixture = "encoder-filter-fixed"
        #else
        let fixture = "encoder-filter-float"
        #endif
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixture,withExtension: "txt",subdirectory: "Fixtures"))
        let expected = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        let cutoffs = [60,60,74,100,82,60,63,95]
        var row = 0
        for rate in [8000,12000,16000,24000,48000] {
            for channels in 1...2 {
                for voice in [false,true] {
                    var filter = EncoderInputFilter(), seed: UInt32 = 42
                    for (frame,cutoff) in cutoffs.enumerated() {
                        let length = (rate/400) << (frame%4)
                        let pcm = (0..<length*channels).map { _ in
                            seed = 1664525 &* seed &+ 1013904223
                            return Float(Int16(truncatingIfNeeded: seed >> 16))/32768
                        }
                        filter = filter.words.withUnsafeBufferPointer { EncoderInputFilter(restoring: $0.baseAddress!) }
                        let output = filter.apply(pcm,rate: rate,channels: channels,voiceCutoff: voice ? cutoff : nil)
                        let hash = output.reduce(UInt32(2166136261)) { hash, sample in
                            #if FixedPoint
                            let word = UInt32(UInt16(bitPattern: Int16(sample*32768)))
                            #else
                            let word = sample.bitPattern
                            #endif
                            return (hash ^ word) &* 16777619
                        }
                        let words = try expected[row].split(separator: " ").map { try XCTUnwrap(UInt32($0)) }
                        XCTAssertEqual([hash]+filter.words,words,"rate \(rate), channels \(channels), cutoff \(voice ? cutoff : 0), frame \(frame)")
                        row += 1
                    }
                }
            }
        }
        XCTAssertEqual(row,expected.count)
    }
}
