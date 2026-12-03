// Swift public-interface cases from tests/test_opus_api.c. See LICENSE.
import Foundation
import XCTest
import Opus

final class UpstreamAPITests: XCTestCase {
    private let rates = [48000,24000,16000,12000,8000]

    func testPacketHeaderQueries() throws {
        XCTAssertThrowsError(try OpusPacket.frameCount(in: [UInt8]())) {
            XCTAssertEqual($0 as? OpusError,.badArgument)
        }
        for toc in 0...255 {
            let one = [UInt8(toc)]
            if toc & 3 == 3 {
                XCTAssertThrowsError(try OpusPacket.frameCount(in: one)) { XCTAssertEqual($0 as? OpusError,.invalidPacket) }
            } else {
                XCTAssertEqual(try OpusPacket.frameCount(in: one),toc & 3 == 0 ? 1 : 2)
            }
            for control in 0...255 {
                let packet = [0xfe,UInt8(toc),UInt8(control)].dropFirst()
                let expected = [1,2,2,control & 63][toc & 3]
                XCTAssertEqual(try OpusPacket.frameCount(in: packet),expected)
            }
            let header = PacketHeader(toc: UInt8(toc))
            let bw = toc >> 4
            let packed = ((bw & 7)*9) & (63-(bw & 8))
            let bandwidth = 1101+((packed+2+(bw & 8 == 0 ? 0 : 12)) >> 4)
            XCTAssertEqual(Int(header.bandwidth.rawValue),bandwidth)
            let cfg = toc >> 3
            let base = ((((3-(cfg & 3))*13) & 119)+9) >> 2
            let frameRate = base*(cfg > 13 ? (cfg & 3 == 3 ? 3 : 4) : 1)*25
            for rate in rates { XCTAssertEqual(header.samplesPerFrame(at: Int32(rate)),rate*3/frameRate) }
        }
        for rate: Int32 in [48000,96000,32000,8000] {
            XCTAssertEqual(try OpusPacket.sampleCount(in: [0],at: rate),Int(rate)/100)
        }
        for packet: [UInt8] in [[3],[255,63]] {
            XCTAssertThrowsError(try OpusPacket.sampleCount(in: packet,at: 48000)) { XCTAssertEqual($0 as? OpusError,.invalidPacket) }
        }
    }

    func testCreationArguments() throws {
        let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"
        let sweep = full ? Array(-4...96000) : [-4,-1,0,1,7999,8000,8001,11025,12000,16000,24000,44100,48000,96000]
        for rate in [Int(Int32.min),Int(Int32.max),-8000]+sweep {
            for channels in 0...3 {
                let supported = rates.contains(rate) && (1...2).contains(channels)
                if supported {
                    _ = try OpusDecoder(sampleRate: rate,channels: channels)
                    for app: OpusApplication in [.audio,.voice,.restrictedLowDelay] {
                        let encoder = try OpusEncoder(sampleRate: rate,channels: channels,application: app)
                        XCTAssertTrue((0..<32767).contains(encoder.lookahead))
                    }
                } else {
                    XCTAssertThrowsError(try OpusDecoder(sampleRate: rate,channels: channels)) { XCTAssertEqual($0 as? OpusError,.badArgument) }
                    XCTAssertThrowsError(try OpusEncoder(sampleRate: rate,channels: channels,application: .voice)) { XCTAssertEqual($0 as? OpusError,.badArgument) }
                }
                if (1...2).contains(channels) && !supported {
                    XCTAssertThrowsError(try MultistreamDecoder(sampleRate: rate,streams: 1,coupledStreams: channels-1,
                                                                mapping: Array([0,1].prefix(channels)))) { XCTAssertEqual($0 as? OpusError,.badArgument) }
                }
            }
        }
    }

    func testDecoderControlsAndBuffers() throws {
        var decoder = try OpusDecoder(sampleRate: 48000,channels: 2)
        XCTAssertEqual(decoder.finalRange,0)
        XCTAssertNil(decoder.bandwidth)
        XCTAssertTrue((-1...0).contains(decoder.pitch))
        let packet: [UInt8] = [252,0,0]
        for frames in [60,480,960] {
            var output = [Int16](repeating: -1,count: 2*frames)
            if frames == 960 {
                XCTAssertEqual(try output.withUnsafeMutableBufferPointer { try decoder.decode(packet,into: $0) },960)
            } else {
                XCTAssertThrowsError(try output.withUnsafeMutableBufferPointer { try decoder.decode(packet,into: $0) }) {
                    XCTAssertEqual($0 as? OpusError,.bufferTooSmall)
                }
                XCTAssertEqual(output.first,-1)
            }
        }
        XCTAssertEqual(try decoder.decodeFloat(packet).count,1920)
        XCTAssertEqual(try decoder.decodeInt16([1]).count,1920)
        XCTAssertTrue((-1...0).contains(decoder.pitch))
        XCTAssertEqual(decoder.lastPacketDuration,960)
        XCTAssertEqual(decoder.gainQ8,0)
        decoder.gainQ8 = -15
        decoder.reset()
        XCTAssertEqual(decoder.gainQ8,-15)
        XCTAssertEqual(decoder.lastPacketDuration,0)
        XCTAssertThrowsError(try decoder.decodeInt16([255,49]+Array(repeating: 0,count: 49))) {
            XCTAssertEqual($0 as? OpusError,.invalidPacket)
        }
    }
    func testMultistreamCreationAndControls() throws {
        for (streams,coupled,map) in [(1,0,[0,1]),(0,0,[0]),(1,-1,[0]),(255,1,[0]),(-1,2,[0]),
                                       (-1,-1,[0]),(2,0,[255,1,2]),(1,1,[]),(1,1,Array(repeating: 0,count: 256)),
                                       (255,0,Array(repeating: 0,count: 256)),(255,1,Array(repeating: 0,count: 255))] {
            XCTAssertThrowsError(try MultistreamDecoder(sampleRate: 48000,streams: streams,coupledStreams: coupled,mapping: map.map(UInt8.init))) {
                XCTAssertEqual($0 as? OpusError,.badArgument)
            }
        }
        for (streams,coupled,map) in [(1,0,[0,0]),(4,1,[0]),(1,1,[0,0]),(2,0,[0,255]),(2,1,[0,0,0]),(2,1,[0,255,1,2])] {
            var decoder = try MultistreamDecoder(sampleRate: 48000,streams: streams,coupledStreams: coupled,mapping: map.map(UInt8.init))
            XCTAssertEqual(decoder.finalRange,0)
            XCTAssertNil(decoder.bandwidth)
            XCTAssertTrue((-1...0).contains(decoder.pitch))
            XCTAssertThrowsError(try decoder.decoder(at: -1))
            XCTAssertThrowsError(try decoder.decoder(at: streams))
            XCTAssertThrowsError(try decoder.setComplexity(11))
            for stream in 0..<streams {
                XCTAssertEqual(try decoder.decoder(at: stream).gainQ8,0)
            }
            decoder.gainQ8 = 15
            try decoder.setComplexity(5)
            for stream in 0..<streams {
                let child = try decoder.decoder(at: stream)
                XCTAssertEqual(child.gainQ8,15)
                XCTAssertEqual(child.complexity,5)
            }
            decoder.reset()
            XCTAssertEqual(decoder.gainQ8,15)
            XCTAssertEqual(decoder.complexity,5)
        }
    }

    func testMultistreamDecoderOutputSizes() throws {
        XCTAssertThrowsError(try MultistreamDecoder(sampleRate: 48001,streams: 4,coupledStreams: 1,mapping: [0,255,1,2,3])) {
            XCTAssertEqual($0 as? OpusError,.badArgument)
        }
        var decoder = try MultistreamDecoder(sampleRate: 48000,streams: 1,coupledStreams: 1,mapping: [0,255])
        let packet: [UInt8] = [252,0,0]
        for size in [60,480,960] {
            var pcm = [Int16](repeating: -1,count: size*2)
            try pcm.withUnsafeMutableBufferPointer { output in
                if size < 960 {
                    XCTAssertThrowsError(try decoder.decode(packet,into: output)) {
                        XCTAssertEqual($0 as? OpusError,.bufferTooSmall)
                    }
                    XCTAssertEqual(decoder.lastPacketDuration,0)
                } else {
                    XCTAssertEqual(try decoder.decode(packet,into: output),960)
                    for j in stride(from: 1,to: output.count,by: 2) { XCTAssertEqual(output[j],0) }
                }
            }
        }
        XCTAssertEqual(try decoder.decodeFloat(packet).count,1920)
        XCTAssertEqual(decoder.lastPacketDuration,960)
        let twoFrames: [UInt8] = [packet[0] | 1, 0, 0, 0, 0]
        let range = decoder.finalRange
        XCTAssertThrowsError(try decoder.recoverFloat(samples: 0, from: twoFrames)) {
            XCTAssertEqual($0 as? OpusError, .badArgument)
        }
        XCTAssertThrowsError(try decoder.recoverInt16(samples: 960, from: twoFrames)) {
            XCTAssertEqual($0 as? OpusError, .bufferTooSmall)
        }
        XCTAssertEqual(decoder.finalRange, range)
        XCTAssertEqual(decoder.lastPacketDuration, 960)
        var recovery = decoder
        XCTAssertEqual(try recovery.recoverFloat(samples: 1920, from: twoFrames).count, 3840)
        XCTAssertThrowsError(try decoder.decodeInt16([255,49]+Array(repeating: 0,count: 49))) {
            XCTAssertEqual($0 as? OpusError,.invalidPacket)
        }
        let copy = try decoder.decoder(at: 0)
        decoder.reset()
        XCTAssertEqual(copy.lastPacketDuration,960)
        XCTAssertEqual(decoder.lastPacketDuration,0)
    }

    func testTypedEncoderControls() throws {
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 2,application: .voice)
        for application: OpusApplication in [.audio,.restrictedLowDelay,.voice] {
            try encoder.setApplication(application)
            XCTAssertEqual(encoder.application,application)
        }
        XCTAssertNil(OpusApplication(rawValue: -1000))
        for bitrate in [500,256000] {
            try encoder.setRateControl(.bitsPerSecond(bitrate))
            XCTAssertEqual(encoder.bitrate,bitrate)
            XCTAssertEqual(encoder.rateControl,.bitsPerSecond(bitrate))
        }
        for value in [-12345,0] { XCTAssertThrowsError(try encoder.setBitrate(value)) }
        for bandwidth: OpusBandwidth in [.narrow,.full,.wide,.medium,.superwide] {
            encoder.requestedBandwidth = bandwidth
            encoder.maximumBandwidth = bandwidth
            XCTAssertEqual(encoder.requestedBandwidth,bandwidth)
            XCTAssertEqual(encoder.maximumBandwidth,bandwidth)
        }
        encoder.requestedBandwidth = nil
        XCTAssertNil(encoder.requestedBandwidth)
        XCTAssertNil(OpusBandwidth(rawValue: -2))
        XCTAssertNil(OpusBandwidth(rawValue: OpusBandwidth.full.rawValue+1))
        for signal: OpusSignal in [.music,.voice,.automatic] {
            encoder.signal = signal
            XCTAssertEqual(encoder.signal,signal)
        }
        XCTAssertNil(OpusSignal(rawValue: Int32.max))
        for fec: OpusFEC in [.on,.speechOnly,.off] {
            encoder.fec = fec
            XCTAssertEqual(encoder.fec,fec)
            XCTAssertEqual(encoder.inBandFEC,fec != .off)
        }
        XCTAssertNil(OpusFEC(rawValue: -1))
        XCTAssertNil(OpusFEC(rawValue: 3))
        XCTAssertFalse(encoder.predictionDisabled)
        for flag in [true,false] {
            encoder.predictionDisabled = flag
            encoder.discontinuousTransmission = flag
            encoder.variableBitrate = flag
            encoder.constrainedVariableBitrate = flag
            XCTAssertEqual(encoder.predictionDisabled,flag)
            XCTAssertEqual(encoder.discontinuousTransmission,flag)
            XCTAssertEqual(encoder.variableBitrate,flag)
            XCTAssertEqual(encoder.constrainedVariableBitrate,flag)
        }
        for duration: OpusFrameDuration in [.ms2_5,.ms5,.ms10,.ms20,.ms40,.ms60,.ms80,.ms100,.ms120,.argument] {
            encoder.frameDuration = duration
            XCTAssertEqual(encoder.frameDuration,duration)
        }
        XCTAssertNil(OpusFrameDuration(rawValue: -1))
        XCTAssertNil(OpusFrameDuration(rawValue: 0))
        encoder.reset()
        let intPacket = try encoder.encode([Int16](repeating: 0,count: 1920))
        let floatPacket = try encoder.encode([Float](repeating: 0,count: 1920))
        XCTAssertTrue((1...1276).contains(intPacket.count))
        XCTAssertTrue((1...1276).contains(floatPacket.count))
    }

    func testEncoderControlRangesAndReset() throws {
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 2,application: .voice)
        XCTAssertEqual(encoder.finalRange,0)
        for value in [-1,11] { XCTAssertThrowsError(try encoder.setComplexity(value)) }
        for value in 0...10 { try encoder.setComplexity(value); XCTAssertEqual(encoder.complexity,value) }
        for value in [-1,101] { XCTAssertThrowsError(try encoder.setExpectedLossPercent(value)) }
        for value in 0...100 { try encoder.setExpectedLossPercent(value); XCTAssertEqual(encoder.expectedLossPercent,value) }
        for value in [7,25] { XCTAssertThrowsError(try encoder.setLSBDepth(value)) }
        for value in 8...24 { try encoder.setLSBDepth(value); XCTAssertEqual(encoder.lsbDepth,value) }
        for value in [0,3] { XCTAssertThrowsError(try encoder.setForcedChannels(value)) }
        for value: Int? in [1,2,nil] { try encoder.setForcedChannels(value); XCTAssertEqual(encoder.forcedChannels,value) }
        try encoder.setApplication(.audio)
        try encoder.setBitrate(1073741832)
        XCTAssertEqual(encoder.bitrate,600000)
        XCTAssertThrowsError(try encoder.setBitrate(0))
        try encoder.setRateControl(.automatic)
        let samples = [Int16](repeating: 0,count: 1920)
        _ = try encoder.encode(samples,maximumBytes: 500)
        XCTAssertThrowsError(try encoder.setApplication(.voice))
        encoder.reset()
        try encoder.setApplication(.voice)
        XCTAssertEqual(encoder.finalRange,0)
    }

    func testMultichannelCallerBuffers() throws {
        let layout = try OpusChannelLayout(channels: 3,mappingFamily: 1)
        var encoder = try MultistreamEncoder(sampleRate: 48000,layout: layout,bitrate: 80000)
        let samples = (0..<2880).map { Int16(($0%249-124)*54) }
        var packet = [UInt8](repeating: 0xab,count: 1002)
        let length = try packet.withUnsafeMutableBufferPointer { output in
            try samples.withUnsafeBufferPointer { try encoder.encode($0,into: .init(rebasing: output[1...1000])) }
        }
        XCTAssertEqual(packet.first,0xab); XCTAssertEqual(packet.last,0xab)
        let bytes = Array(packet[1...length])
        var decoder = try MultistreamDecoder(sampleRate: 48000,streams: layout.streams,coupledStreams: layout.coupledStreams,mapping: layout.mapping)
        var original = decoder
        let expected = try original.decodeInt16(bytes)
        var pcm = [Int16](repeating: -2,count: samples.count+2)
        try pcm.withUnsafeMutableBufferPointer { output in
            XCTAssertThrowsError(try decoder.decode(bytes,into: .init(rebasing: output[1..<samples.count])))
            XCTAssertEqual(decoder.finalRange,0)
            XCTAssertEqual(try decoder.decode(bytes,into: .init(rebasing: output[1...samples.count])),960)
        }
        XCTAssertEqual(Array(pcm.dropFirst().dropLast()),expected)
        XCTAssertEqual(pcm.first,-2); XCTAssertEqual(pcm.last,-2)

        var projection = try ProjectionEncoder(sampleRate: 48000,channels: 4,bitrate: 96000)
        let input = (0..<3840).map { Float($0%217-108)/500 }
        let n = try input.withUnsafeBufferPointer { src in
            try packet.withUnsafeMutableBufferPointer { try projection.encode(src,into: $0) }
        }
        let encoded = Array(packet.prefix(n))
        var demix = try ProjectionDecoder(sampleRate: 48000,channels: 4,streams: projection.streams,
                                           coupledStreams: projection.coupledStreams,demixingMatrix: projection.demixingMatrix)
        var copy = demix
        let projected = try copy.decodeFloat(encoded)
        var floats = [Float](repeating: -2,count: input.count+2)
        try floats.withUnsafeMutableBufferPointer { output in
            XCTAssertThrowsError(try demix.decode(encoded,into: .init(rebasing: output[1..<input.count])))
            XCTAssertEqual(demix.finalRange,0)
            XCTAssertEqual(try demix.decode(encoded,into: .init(rebasing: output[1...input.count])),960)
        }
        XCTAssertEqual(Array(floats.dropFirst().dropLast()),projected)
        XCTAssertEqual(floats.first,-2); XCTAssertEqual(floats.last,-2)
    }

}
