#if DRED
import Foundation
import XCTest
@testable import Opus

final class DREDTests: XCTestCase {
    func testReleaseModelAndLatents() throws {
        let packet = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "dred",withExtension: "packet",subdirectory: "Fixtures")))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "dred",withExtension: "txt",subdirectory: "Fixtures"))
        let expected = try String(contentsOf: url,encoding: .utf8).split(whereSeparator: \.isWhitespace).map { try XCTUnwrap(Float($0)) }
        let result = try XCTUnwrap(OpusRedundancy.parse(Array(packet),maximumSamples: 48000,sampleRate: 48000))
        XCTAssertEqual(result.sampleCount,Int(expected[0]))
        XCTAssertEqual(result.endOffset,Int(expected[1]))
        XCTAssertEqual(result.latents.count,Int(expected[2]))
        XCTAssertEqual(result.frameOffset,Int(expected[3]))
        let decoded = try result.state+result.latents.flatMap { $0 }+result.features()
        XCTAssertEqual(decoded.count+4,expected.count)
        for (i,value) in decoded.enumerated() {
            XCTAssertEqual(value,expected[i+4],accuracy: i < 19+21*result.latents.count ? 1e-6 : 2e-4,"Element \(i)")
        }
    }

    func testRedundancyEncoderParity() throws {
        try compareRedundancyPayloads(longFrames: false)
    }

    func testDelayedRedundancyUsesOldestCompleteVoiceWindow() throws {
        var encoder = try RedundancyEncoder.initial.get()
        encoder.length = encoder.latents.count
        encoder.latentOffset = 1
        XCTAssertTrue(encoder.payload(chunks: 6, capacity: 96, q0: 6, delta: 3).isEmpty)
        XCTAssertEqual(encoder.lastExtra, 50)

        // Voice resumes while the oldest complete 40 ms window still contains speech.
        encoder.activity[0] = 1
        encoder.activity[encoder.activity.count - 1] = 1
        XCTAssertFalse(encoder.payload(chunks: 6, capacity: 96, q0: 6, delta: 3).isEmpty)
        XCTAssertEqual(encoder.lastExtra, 0)
    }

    func testLongRedundancyEncoderFrames() throws {
        try compareRedundancyPayloads(longFrames: true)
    }

    private func compareRedundancyPayloads(longFrames: Bool) throws {
        let name = longFrames ? "redundancy-long" : "redundancy"
        let url = try XCTUnwrap(Bundle.module.url(forResource: name,withExtension: "bit",subdirectory: "Fixtures"))
        let fixture = Array(try Data(contentsOf: url))
        var cursor = 0
        for rate in [8000,12000,16000,24000,48000] {
            for channels in 1...2 {
                var encoder = try RedundancyEncoder.initial.get()
                var position = 0
                for frame in 0..<12 {
                    let length = rate/50*channels*(longFrames ? 2 + frame%2 : 1)
                    let pcm = (position..<position+length).map { n -> Float in
                        let sample = (n%317-158)*65 + (n%161-80)*32
                        return Float(sample)/32768
                    }
                    position += length
                    try encoder.process(pcm,rate: rate,channels: channels,delay: 0,active: true)
                    let payload = encoder.payload(chunks: 6,capacity: 96,q0: 6,delta: 3)
                    let count = Int(fixture[cursor]); cursor += 1
                    let expected = fixture[cursor..<cursor+count]
                    XCTAssertEqual(Array(payload.dropFirst(2)),Array(expected),"Rate \(rate), channels \(channels), frame \(frame)")
                    cursor += count
                }
            }
        }
        XCTAssertEqual(cursor,fixture.count)
    }

    #if !FixedPoint
    func testChangingRedundancyDurationAgainstReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "dred-duration", withExtension: "bit", subdirectory: "Fixtures"))
        let reference = try Data(contentsOf: url)
        var encoder = try OpusEncoder(sampleRate: 16000, channels: 1, bitrate: 64000, application: .audio)
        encoder.variableBitrate = true
        encoder.constrainedVariableBitrate = true
        try encoder.setComplexity(9)
        try encoder.setExpectedLossPercent(20)
        try encoder.setRedundancyDuration(20)
        var cursor = 0
        for frame in 0..<64 {
            if frame == 14 || frame == 29 { try encoder.setRedundancyDuration(0) }
            if frame == 48 {
                encoder.reset()
                XCTAssertEqual(encoder.redundancyDuration, 0)
            }
            if frame == 18 || frame == 29 || frame == 56 { try encoder.setRedundancyDuration(20) }
            let firstSample = frame * 320
            var pcm = [Int16](repeating: 0, count: 320)
            for i in pcm.indices {
                let phase = (firstSample + i) % 111
                pcm[i] = Int16((phase - 55) * 243)
            }
            let packet = try encoder.encode(pcm)
            guard cursor+8 <= reference.count else { return XCTFail("Missing reference frame \(frame)") }
            let length = reference[cursor..<cursor+4].reduce(0) { ($0 << 8) | Int($1) }
            let range = reference[cursor+4..<cursor+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            cursor += 8
            guard cursor+length <= reference.count else { return XCTFail("Truncated reference frame \(frame)") }
            XCTAssertEqual(packet, Array(reference[cursor..<cursor+length]), "Frame \(frame)")
            XCTAssertEqual(encoder.finalRange, range, "Frame \(frame)")
            cursor += length
        }
        XCTAssertEqual(cursor, reference.count)
    }
    #endif

    func testEncodedRedundancyAndCopies() throws {
        var encoder = try OpusEncoder(sampleRate: 16000,channels: 1,bitrate: 64000)
        encoder.variableBitrate = true
        try encoder.setRedundancyDuration(20); try encoder.setExpectedLossPercent(20)
        let frame = (0..<320).map { Float($0%111-55)/120 }
        try encoder.setComplexity(0)
        for _ in 0..<12 {
            let packet = try encoder.encode(frame)
            XCTAssertNil(try OpusRedundancy.parse(packet,maximumSamples: 16000,sampleRate: 16000))
        }
        try encoder.setComplexity(10)
        for duration in [920,920,1560,1560,2200,2200,2840,2840,3480,3480] {
            let packet = try encoder.encode(frame)
            XCTAssertEqual(try OpusRedundancy.parse(packet,maximumSamples: 16000,sampleRate: 16000)?.sampleCount,duration)
        }
        var copy = encoder
        let packet = try encoder.encode(frame)
        XCTAssertEqual(try copy.encode(frame),packet)
        let redundant = try XCTUnwrap(OpusRedundancy.parse(packet,maximumSamples: 16000,sampleRate: 16000))
        XCTAssertGreaterThan(redundant.sampleCount,320)
        var decoder = try OpusDecoder(sampleRate: 16000,channels: 1)
        XCTAssertEqual(try decoder.decodeInt16(packet).count,320)
        XCTAssertEqual(decoder.finalRange,encoder.finalRange)
        let recovered = try decoder.recoverFloat(samples: 320,redundancy: redundant,offset: redundant.sampleCount)
        XCTAssertEqual(recovered.count,320)
        XCTAssertTrue(recovered.allSatisfy(\.isFinite))
    }

    func testRandomDRED() throws {
        var rng = SeededRandom()
        let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"
        for _ in 0..<(full ? 10_000_000 : 1000) {
            let count = Int(rng.next()%201)
            let packet = (0..<count).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            let deferred = rng.next() & 1 != 0
            do {
                if let result = try OpusRedundancy.parse(packet,maximumSamples: 48000,sampleRate: 48000) {
                    if !deferred { _ = try result.features() }
                    if result.sampleCount > 0 {
                        XCTAssertEqual(try result.features().count, result.latents.count*80)
                        XCTAssertGreaterThanOrEqual(result.sampleCount,result.endOffset)
                    }
                }
            } catch OpusError.invalidPacket { continue }
        }
    }
}
#endif
