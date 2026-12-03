// Encoding scenarios and PCM from tests/opus_encode_regressions.c, libopus 1.5.2.
import Foundation
import XCTest
import Opus

final class EncoderRegressionTests: XCTestCase {
    private func samples(_ offset: Int, _ count: Int) throws -> [Int16] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "encoder-regressions",withExtension: "pcm",subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        return (offset..<offset+count).map { i in
            Int16(bitPattern: UInt16(bytes[2*i]) | UInt16(bytes[2*i+1]) << 8)
        }
    }

    // celt_ec_internal_error
    func testCELTControlChanges() throws {
        let layout = try OpusChannelLayout(channels: 1,mappingFamily: 1)
        var encoder = try MultistreamEncoder(sampleRate: 16000,layout: layout,bitrate: 64000,application: .voice)
        encoder.variableBitrate = true
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = false
            stream.predictionDisabled = true
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = false
            try stream.setComplexity(0)
            stream.maximumBandwidth = .narrow
            stream.requestedBandwidth = nil
            try stream.setLSBDepth(8)
            stream.inBandFEC = false
            try stream.setExpectedLossPercent(0)
        }
        try encoder.setRateControl(.automatic)
        XCTAssertFalse(try encoder.encode(samples(0,320),maximumBytes: 2460).isEmpty)
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = true
            stream.predictionDisabled = true
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = true
            try stream.setComplexity(10)
            stream.maximumBandwidth = .full
            stream.requestedBandwidth = .full
            try stream.setLSBDepth(18)
            stream.inBandFEC = true
            try stream.setExpectedLossPercent(90)
        }
        try encoder.setBitrate(280130)
        XCTAssertFalse(try encoder.encode(samples(320,160),maximumBytes: 2460).isEmpty)
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = true
            stream.predictionDisabled = true
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = true
            try stream.setComplexity(10)
            stream.maximumBandwidth = .full
            stream.requestedBandwidth = .full
            try stream.setLSBDepth(18)
            stream.inBandFEC = true
            try stream.setExpectedLossPercent(90)
        }
        try encoder.setBitrate(280130)
        XCTAssertFalse(try encoder.encode(samples(480,160),maximumBytes: 2460).isEmpty)
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = true
            stream.predictionDisabled = true
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = true
            try stream.setComplexity(10)
            stream.maximumBandwidth = .full
            stream.requestedBandwidth = .full
            try stream.setLSBDepth(18)
            stream.inBandFEC = true
            try stream.setExpectedLossPercent(90)
        }
        try encoder.setBitrate(280130)
        XCTAssertFalse(try encoder.encode(samples(640,160),maximumBytes: 2460).isEmpty)
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = true
            stream.predictionDisabled = true
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = true
            try stream.setComplexity(10)
            stream.maximumBandwidth = .full
            stream.requestedBandwidth = .full
            try stream.setLSBDepth(18)
            stream.inBandFEC = true
            try stream.setExpectedLossPercent(90)
        }
        try encoder.setBitrate(280130)
        XCTAssertFalse(try encoder.encode(samples(800,160),maximumBytes: 2460).isEmpty)
        try encoder.configureStreams { stream in
            stream.signal = .voice
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = true
            stream.predictionDisabled = true
            stream.phaseInversionDisabled = true
            stream.discontinuousTransmission = true
            try stream.setComplexity(0)
            stream.maximumBandwidth = .narrow
            stream.requestedBandwidth = nil
            try stream.setLSBDepth(12)
            stream.inBandFEC = false
            try stream.setExpectedLossPercent(41)
        }
        try encoder.setBitrate(21425)
        XCTAssertFalse(try encoder.encode(samples(960,40),maximumBytes: 2460).isEmpty)
    }

    // mscbr_encode_fail10
    func testLargeCoupledLayout() throws {
        let layout = try OpusChannelLayout(streams: 254,coupledStreams: 1,mapping: (0..<255).map(UInt8.init))
        var encoder = try MultistreamEncoder(sampleRate: 8000,layout: layout,bitrate: 64000,application: .restrictedLowDelay)
        encoder.variableBitrate = true
        try encoder.configureStreams { stream in
            stream.signal = .voice
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = false
            stream.predictionDisabled = false
            try stream.setForcedChannels(min(2, stream.channels))
            stream.phaseInversionDisabled = true
            stream.discontinuousTransmission = true
            try stream.setComplexity(2)
            stream.maximumBandwidth = .narrow
            stream.requestedBandwidth = nil
            try stream.setLSBDepth(14)
            stream.inBandFEC = false
            try stream.setExpectedLossPercent(57)
        }
        try encoder.setBitrate(3642675)
        XCTAssertFalse(try encoder.encode([Int16](repeating: 0,count: 5100),maximumBytes: 627300).isEmpty)
    }

    // mscbr_encode_fail
    func testLowBitrateMultistream() throws {
        let layout = try OpusChannelLayout(streams: 189,coupledStreams: 3,mapping: (0..<192).map(UInt8.init))
        var encoder = try MultistreamEncoder(sampleRate: 8000,layout: layout,bitrate: 64000,application: .restrictedLowDelay)
        encoder.variableBitrate = true
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = false
            stream.constrainedVariableBitrate = false
            stream.predictionDisabled = false
            try stream.setForcedChannels(nil)
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = false
            try stream.setComplexity(0)
            stream.maximumBandwidth = .medium
            stream.requestedBandwidth = nil
            try stream.setLSBDepth(8)
            stream.inBandFEC = false
            try stream.setExpectedLossPercent(0)
        }
        try encoder.setBitrate(15360)
        XCTAssertFalse(try encoder.encode([Int16](repeating: 0,count: 3840),maximumBytes: 472320).isEmpty)
    }

    // surround_analysis_uninit
    func testSurroundRateChange() throws {
        let layout = try OpusChannelLayout(channels: 3,mappingFamily: 1)
        var encoder = try MultistreamEncoder(sampleRate: 24000,layout: layout,bitrate: 64000,application: .audio)
        encoder.variableBitrate = true
        try encoder.configureStreams { stream in
            stream.signal = .voice
            stream.variableBitrate = true
            stream.constrainedVariableBitrate = true
            stream.predictionDisabled = false
            try stream.setForcedChannels(nil)
            stream.phaseInversionDisabled = false
            stream.discontinuousTransmission = false
            try stream.setComplexity(0)
            stream.maximumBandwidth = .narrow
            stream.requestedBandwidth = .narrow
            try stream.setLSBDepth(8)
            stream.inBandFEC = true
        }
        try encoder.setBitrate(84315)
        XCTAssertFalse(try encoder.encode((0..<2880).map { Int16(($0*137)%16381-8190) },maximumBytes: 7380).isEmpty)
        try encoder.configureStreams { stream in
            stream.signal = .music
            stream.variableBitrate = true
            stream.constrainedVariableBitrate = false
            stream.predictionDisabled = true
            try stream.setForcedChannels(nil)
            stream.phaseInversionDisabled = true
            stream.discontinuousTransmission = true
            try stream.setComplexity(6)
            stream.maximumBandwidth = .narrow
            stream.requestedBandwidth = nil
            try stream.setLSBDepth(9)
            stream.inBandFEC = true
            try stream.setExpectedLossPercent(5)
        }
        try encoder.setBitrate(775410)
        XCTAssertFalse(try encoder.encode((0..<4320).map { Int16(($0*137)%16381-8190) },maximumBytes: 7380).isEmpty)
    }

    // ec_enc_shrink_assert
    func testConstrainedOutputAfterRateChange() throws {
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 1,application: .audio)
        encoder.variableBitrate = true
        try encoder.setComplexity(10)
        try encoder.setExpectedLossPercent(6)
        try encoder.setBitrate(6000)
        XCTAssertFalse(try encoder.encode(samples(1000,960),maximumBytes: 2000).isEmpty)
        encoder.signal = .voice
        encoder.predictionDisabled = true
        encoder.requestedBandwidth = .superwide
        encoder.inBandFEC = true
        try encoder.setBitrate(15600)
        XCTAssertFalse(try encoder.encode(samples(1960,2880),maximumBytes: 122).isEmpty)
        encoder.signal = .music
        try encoder.setBitrate(27000)
        XCTAssertFalse(try encoder.encode([Int16](repeating: 0,count: 2880),maximumBytes: 122).isEmpty)
    }

    // ec_enc_shrink_assert2
    func testShortOutputAfterSilence() throws {
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 1,application: .audio)
        encoder.variableBitrate = true
        try encoder.setComplexity(6)
        encoder.signal = .voice
        encoder.requestedBandwidth = .full
        try encoder.setExpectedLossPercent(26)
        try encoder.setBitrate(27000)
        XCTAssertFalse(try encoder.encode([Int16](repeating: 0,count: 960),maximumBytes: 2000).isEmpty)
        encoder.signal = .music
        XCTAssertFalse(try encoder.encode(samples(4840,480),maximumBytes: 19).isEmpty)
    }

    // silk_gain_assert
    func testLowRateLongSpeechPacket() throws {
        var encoder = try OpusEncoder(sampleRate: 8000,channels: 1,application: .audio)
        encoder.variableBitrate = true
        try encoder.setComplexity(3)
        encoder.maximumBandwidth = .narrow
        try encoder.setBitrate(6000)
        XCTAssertFalse(try encoder.encode([Int16](repeating: 0,count: 160),maximumBytes: 1000).isEmpty)
        encoder.variableBitrate = false
        try encoder.setComplexity(0)
        encoder.maximumBandwidth = .medium
        try encoder.setBitrate(2867)
        XCTAssertFalse(try encoder.encode(samples(5320,960),maximumBytes: 1000).isEmpty)
    }

}
