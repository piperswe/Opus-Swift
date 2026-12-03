#if CustomModes
import Foundation
import XCTest
@testable import Opus

final class CustomModeTests: XCTestCase {
    func testReleasePacketAndPCM() throws {
        func fixture(_ ext: String, name: String = "custom") throws -> [UInt8] {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name,withExtension: ext,subdirectory: "Fixtures"))
            return Array(try Data(contentsOf: url))
        }
        let bytes = try fixture("bit")
        #if FixedPoint
        let reference = try fixture("pcm", name: "custom-fixed")
        #else
        let reference = try fixture("pcm")
        #endif
        let mode = try OpusCustomMode(sampleRate: 44100,frameSize: 256)
        var decoder = try OpusCustomDecoder(mode: mode,channels: 2)
        let packet = Array(bytes.dropFirst(8))
        XCTAssertThrowsError(try decoder.decodeFloat(packet,frameSize: 255))
        let output = try decoder.decodeInt16(packet,frameSize: 256)
        XCTAssertEqual(decoder.finalRange,bytes[4..<8].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) })
        XCTAssertEqual(output.count*2,reference.count)
        for (i,v) in output.enumerated() {
            let expected = Int16(bitPattern: UInt16(reference[2*i]) | UInt16(reference[2*i+1]) << 8)
            XCTAssertLessThanOrEqual(abs(Int(v)-Int(expected)),1)
        }
        var copy = decoder
        XCTAssertEqual(try copy.decodeFloat(nil,frameSize: 256),try decoder.decodeFloat(nil,frameSize: 256))
    }

    func testEncoderControlsAcrossResetAndCopy() throws {
        let mode = try OpusCustomMode(sampleRate: 44100,frameSize: 256)
        var encoder = try OpusCustomEncoder(mode: mode,channels: 2)
        XCTAssertNil(encoder.bitrate)
        XCTAssertEqual(encoder.complexity,5)
        XCTAssertThrowsError(try encoder.setBitrate(500))
        try encoder.setBitrate(600000)
        XCTAssertEqual(encoder.bitrate,520000)
        try encoder.setBitrate(44000)
        try encoder.setLSBDepth(12)
        try encoder.setExpectedLossPercent(15)
        encoder.phaseInversionDisabled = true
        let pcm = (0..<512).map { Int16(($0%373-186)*92) }
        let cbr = try encoder.encode(pcm,bytes: 241)
        XCTAssertEqual(cbr.count,(44000*256+4*44100)/(8*44100))
        encoder.variableBitrate = true
        encoder.constrainedVariableBitrate = false
        for _ in 0..<5 { _ = try encoder.encode(pcm,bytes: 241) }
        var copy = encoder
        let packet = try encoder.encode(pcm,bytes: 241)
        encoder.reset()
        XCTAssertEqual(try copy.encode(pcm,bytes: 241),packet)
        XCTAssertEqual(encoder.lsbDepth,12)
        XCTAssertEqual(encoder.expectedLossPercent,15)
        XCTAssertTrue(encoder.phaseInversionDisabled)
        XCTAssertTrue(encoder.variableBitrate)
        XCTAssertFalse(encoder.constrainedVariableBitrate)
        XCTAssertEqual(encoder.bitrate,44000)
    }

    func testMinimumPacketCapacity() throws {
        let mode = try OpusCustomMode(sampleRate: 44100, frameSize: 256)
        var encoder = try OpusCustomEncoder(mode: mode, channels: 1)
        let pcm = (0..<256).map { Int16(($0-128)*91) }
        for _ in 0..<3 {
            XCTAssertThrowsError(try encoder.encode(pcm, bytes: 1))
            XCTAssertEqual(try encoder.encode(pcm, bytes: 2), [0x08, 0xf6])
            XCTAssertEqual(encoder.finalRange, 0x01bffc80)
        }
    }

    func testCallerBuffersAndSlices() throws {
        let mode = try OpusCustomMode(sampleRate: 44100, frameSize: 256)
        var encoder = try OpusCustomEncoder(mode: mode, channels: 2)
        try encoder.setBitrate(44000)
        var referenceEncoder = encoder
        let samples = (0..<514).map { Int16(($0 % 373 - 186) * 92) }
        let input = Array(samples[1...512])
        let floats = samples.map { Float($0) / 32768 }
        var storage = [UInt8](repeating: 0xab, count: 243)
        var decoder = try OpusCustomDecoder(mode: mode, channels: 2)
        var referenceDecoder = decoder

        for floating in [false, true] {
            let reference = try referenceEncoder.encode(input, bytes: 241)
            let count = try storage.withUnsafeMutableBufferPointer { buffer in
                let output = UnsafeMutableBufferPointer(rebasing: buffer[1...241])
                if floating {
                    return try floats.withUnsafeBufferPointer {
                        try encoder.encode(.init(rebasing: $0[1...512]), into: output)
                    }
                }
                return try samples.withUnsafeBufferPointer {
                    let pcm = UnsafeBufferPointer(rebasing: $0[1...512])
                    XCTAssertThrowsError(try encoder.encode(pcm, into: .init(rebasing: output.prefix(1))))
                    return try encoder.encode(pcm, into: output)
                }
            }
            XCTAssertEqual(count, reference.count)
            XCTAssertEqual(storage[0], 0xab)
            XCTAssertEqual(Array(storage[1...count]), reference)
            XCTAssertTrue(storage[(count+1)...].allSatisfy { $0 == 0xab })
            XCTAssertEqual(encoder.finalRange, referenceEncoder.finalRange)

            if floating {
                var pcm = [Float](repeating: 42, count: 516)
                let expected = try referenceDecoder.decodeFloat(reference, frameSize: 256)
                try pcm.withUnsafeMutableBufferPointer {
                    let frames = try decoder.decode(reference, into: .init(rebasing: $0[1..<515]))
                    XCTAssertEqual(frames, 256)
                }
                XCTAssertEqual(Array(pcm[1...512]), expected)
                XCTAssertEqual(pcm[0], 42)
                XCTAssertEqual(Array(pcm.suffix(3)), [42, 42, 42])
            } else {
                var pcm = [Int16](repeating: 123, count: 516)
                let expected = try referenceDecoder.decodeInt16(reference, frameSize: 256)
                try pcm.withUnsafeMutableBufferPointer {
                    let tooSmall = UnsafeMutableBufferPointer(rebasing: $0[1...511])
                    XCTAssertThrowsError(try decoder.decode(reference, into: tooSmall)) { error in
                        XCTAssertEqual(error as? OpusError, .bufferTooSmall)
                    }
                    XCTAssertTrue(tooSmall.allSatisfy { $0 == 123 })
                    let frames = try decoder.decode(reference, into: .init(rebasing: $0[1..<515]))
                    XCTAssertEqual(frames, 256)
                }
                XCTAssertEqual(Array(pcm[1...512]), expected)
                XCTAssertEqual(pcm[0], 123)
                XCTAssertEqual(Array(pcm.suffix(3)), [123, 123, 123])
            }
            XCTAssertEqual(decoder.finalRange, referenceDecoder.finalRange)
        }
        var concealed = [Float](repeating: 0, count: 512)
        try concealed.withUnsafeMutableBufferPointer {
            let frames = try decoder.decode(nil, into: $0)
            XCTAssertEqual(frames, 256)
        }
        XCTAssertEqual(concealed, try referenceDecoder.decodeFloat(nil, frameSize: 256))
    }

    func testCustomRatesAndDurations() throws {
        for (rate,n) in [(8000,80),(16000,160),(32000,320),(44100,512),(48000,192),(96000,960)] {
            let mode = try OpusCustomMode(sampleRate: rate,frameSize: n)
            var encoder = try OpusCustomEncoder(mode: mode,channels: 1)
            var decoder = try OpusCustomDecoder(mode: mode,channels: 1)
            let samples = (0..<n).map { Float(sin(Double($0)/17)*0.3) }
            let bytes = try encoder.encode(samples,bytes: 80)
            XCTAssertEqual(bytes.count,80)
            let pcm = try decoder.decodeFloat(bytes,frameSize: n)
            XCTAssertEqual(pcm.count,n); XCTAssertTrue(pcm.allSatisfy(\.isFinite))
            XCTAssertEqual(decoder.finalRange,encoder.finalRange)
            encoder.reset()
            XCTAssertEqual(try encoder.encode(samples,bytes: 80),bytes)
        }
        XCTAssertThrowsError(try OpusCustomMode(sampleRate: 4000,frameSize: 80))
        XCTAssertThrowsError(try OpusCustomMode(sampleRate: 48000,frameSize: 127))
    }
}
#endif
