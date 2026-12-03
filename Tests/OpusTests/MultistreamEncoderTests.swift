import XCTest
@testable import Opus

final class MultistreamEncoderTests: XCTestCase {
    // tests/test_opus_projection.c, test_simple_matrix.
    func testSimpleMatrix() {
        let coefficients: [Int16] = [0,32767,0,0, 32767,0,0,0, 0,0,0,32767]
        let samples: [Int16] = [32767,0,-32768, 29491,-3277,-29491, 26214,-6554,-26214,
                                22938,-9830,-22938, 19661,-13107,-19661, 16384,-16384,-16384,
                                13107,-19661,-13107, 9830,-22938,-9830, 6554,-26214,-6554, 3277,-29491,-3277]
        let shorts = ProjectionMatrix.multiply(samples, coefficients: coefficients, stride: 4, inputs: 3, outputs: 4)
        let floats = ProjectionMatrix.multiply(samples.map { Float($0) / 32768 }, coefficients: coefficients,
                                               stride: 4, inputs: 3, outputs: 4)
        #if FixedPoint
        let fixedInput = ProjectionMatrix.mixEncoderInput(samples, coefficients: coefficients, stride: 4, inputs: 3, outputs: 4)
        #endif
        for frame in 0..<10 {
            let expected = [samples[3*frame+1], samples[3*frame], 0, samples[3*frame+2]]
            for row in 0..<4 {
                XCTAssertEqual(Float(shorts[4*frame+row]), Float(expected[row]), accuracy: 1)
                XCTAssertEqual(floats[4*frame+row]*32768, Float(expected[row]), accuracy: 1)
                #if FixedPoint
                XCTAssertEqual(fixedInput[4*frame+row]*32768, Float(expected[row]), accuracy: 1)
                #endif
            }
        }
    }

    func testSurroundLayouts() throws {
        for (family, channelCounts) in [(0,[1,2]), (1,Array(1...8)), (2,[1,3,4,6,9,11,16,18]), (255,[1,2,5])] {
            for channels in channelCounts {
                let layout = try OpusChannelLayout(channels: channels, mappingFamily: family)
                var encoder = try MultistreamEncoder(sampleRate: 48000, layout: layout, bitrate: channels*64000)
                var decoder = try MultistreamDecoder(sampleRate: 48000, streams: layout.streams,
                                                     coupledStreams: layout.coupledStreams, mapping: layout.mapping)
                let pcm = (0..<120*channels).map { Int16(($0*107) % 3701 - 1850) }
                XCTAssertThrowsError(try encoder.encode(pcm, maximumBytes: 2*layout.streams-2))
                let packet = try encoder.encode(pcm)
                XCTAssertEqual(packet.count, channels*20)
                XCTAssertEqual(try decoder.decodeInt16(packet).count, pcm.count)
                XCTAssertEqual(encoder.finalRange, decoder.finalRange)
                encoder.reset()
                XCTAssertEqual(try encoder.encode(pcm),packet)
            }
        }
        XCTAssertThrowsError(try OpusChannelLayout(channels: 7, mappingFamily: 2))
        XCTAssertThrowsError(try OpusChannelLayout(streams: 2, coupledStreams: 1, mapping: [0,0,2,255]))
    }

    // tests/test_opus_projection.c: test_creation_arguments and test_encode_decode.
    func testProjectionCreationArgumentsAndMusic() throws {
        for channels in 0..<255 {
            let root = Int(Double(channels).squareRoot()), extra = channels-root*root
            let valid = (2...6).contains(root) && (extra == 0 || extra == 2)
            let encoder = try? ProjectionEncoder(sampleRate: 48000,channels: channels,bitrate: 128000,application: .audio)
            XCTAssertEqual(encoder != nil,valid,"channels = " + String(channels))
            if let encoder {
                _ = try ProjectionDecoder(sampleRate: 48000,channels: channels,streams: encoder.streams,
                                          coupledStreams: encoder.coupledStreams,demixingMatrix: encoder.demixingMatrix)
            }
        }
        let channels = 18
        var enc = try ProjectionEncoder(sampleRate: 48000,channels: channels,bitrate: 64000,application: .audio)
        try enc.setBitrate(64*18*1000*(enc.streams+enc.coupledStreams))
        var dec = try ProjectionDecoder(sampleRate: 48000,channels: channels,streams: enc.streams,
                                        coupledStreams: enc.coupledStreams,demixingMatrix: enc.demixingMatrix)
        var a = [Int](repeating: 0,count: channels), b = a, c = a, d = a, j = 0
        var music = [Int16]()
        // The projection program leaves both static words of fast_rand at zero.
        for i in 0..<960 {
            for ch in 0..<channels {
                let t = (j >> 12) ^ (((j >> 10) | (j >> 12)) & 26 & (j >> 7))
                let v = (((j*t)&128)+128) << 15
                b[ch] = v-a[ch]+((b[ch]*61+32) >> 6); a[ch] = v
                c[ch] = (30*(c[ch]+b[ch]+d[ch])+32) >> 6; d[ch] = b[ch]
                music.append(Int16(clamping: (c[ch]+128) >> 8))
                if i.isMultiple(of: 6) { j += 1 }
            }
        }
        let bits = try enc.encode(music,maximumBytes: 32768)
        XCTAssertLessThanOrEqual(bits.count,32768)
        XCTAssertEqual(try dec.decodeInt16(bits).count,music.count)
        XCTAssertEqual(enc.finalRange,dec.finalRange)
    }

    func testProjectionPacketsAgainstRelease() throws {
        #if FixedPoint
        let name = "fixed-projection"
        #else
        let name = "projection"
        #endif
        let url = try XCTUnwrap(Bundle.module.url(forResource: name,withExtension: "bit",subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        var cursor = 0
        for channels in [4,6,9,11,16,18,25,27,36,38] {
            for floatInput in [false,true] {
                var encoder = try ProjectionEncoder(sampleRate: 48000,channels: channels,bitrate: channels*64000)
                encoder.variableBitrate = true
                encoder.constrainedVariableBitrate = true
                var seed: UInt32 = 42
                for frame in 0..<12 {
                    let length = (120 << (frame%4))*channels
                    let pcm = (0..<length).map { _ -> Int16 in
                        seed = 1664525 &* seed &+ 1013904223
                        return Int16(truncatingIfNeeded: seed >> 16)
                    }
                    let packet = floatInput
                        ? try encoder.encode(pcm.map { (Float($0)+0.25)/32768 },maximumBytes: 32768)
                        : try encoder.encode(pcm,maximumBytes: 32768)
                    let size = data[cursor..<cursor+4].reduce(0) { ($0 << 8) | Int($1) }
                    let range = data[cursor+4..<cursor+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    let label = "channels \(channels), float input \(floatInput), frame \(frame)"
                    XCTAssertEqual(encoder.finalRange,range,label)
                    XCTAssertEqual(packet,Array(data[cursor+8..<cursor+8+size]),label)
                    cursor += 8+size
                }
            }
        }
        XCTAssertEqual(cursor,data.count)
    }

    func testProjectionLayouts() throws {
        for channels in [4,6,9,11,16,18,25,27,36,38] {
            var encoder = try ProjectionEncoder(sampleRate: 48000, channels: channels, bitrate: 32000*channels)
            XCTAssertEqual(encoder.demixingMatrix.count, channels*channels*2)
            XCTAssertEqual(encoder.demixingGainQ8, [9,11].contains(channels) ? 3050 : 0)
            var decoder = try ProjectionDecoder(sampleRate: 48000, channels: channels, streams: encoder.streams,
                                                coupledStreams: encoder.coupledStreams, demixingMatrix: encoder.demixingMatrix)
            let pcm = (0..<120*channels).map { Float($0 % 27)/75 }
            let packet = try encoder.encode(pcm)
            XCTAssertEqual(try decoder.decodeFloat(packet).count,pcm.count)
            XCTAssertEqual(encoder.finalRange, decoder.finalRange)
        }
        XCTAssertThrowsError(try ProjectionEncoder(sampleRate: 48000, channels: 7, bitrate: 128000))
    }
}
