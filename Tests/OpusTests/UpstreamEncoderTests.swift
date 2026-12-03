// Derived from generate_music, test_encode and fuzz_encoder_settings in tests/test_opus_encode.c.
import Foundation
import XCTest
@testable import Opus

final class UpstreamEncoderTests: XCTestCase {
    private let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"

    private func music(frames: Int, random: inout UpstreamRandom) -> [Int16] {
        var data = [Int16](repeating: 0,count: 2*frames), j = 0
        var a = [0,0], b = a, c = a, d = a
        guard frames > 2880 else { return data }
        for i in 2880..<frames {
            let tone = (((j*((j >> 12) ^ (((j >> 10) | (j >> 12)) & 26 & (j >> 7)))) & 128)+128) << 15
            for ch in 0..<2 {
                let r = random.next(), v = tone+Int(r&65535)-Int(r >> 16)
                b[ch] = v-a[ch]+((b[ch]*61+32) >> 6); a[ch] = v
                c[ch] = (30*(c[ch]+b[ch]+d[ch])+32) >> 6; d[ch] = b[ch]
                data[2*i+ch] = Int16(clamping: (c[ch]+128) >> 8)
            }
            if i.isMultiple(of: 6) { j += 1 }
        }
        return data
    }

    func testChangingEncoderSettings() throws {
        #if DRED
        let fixture = "dred-encoder-settings"
        #else
        let fixture = "encoder-settings"
        #endif
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixture, withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let reference = try rows.map { row in
            let fields = row.split(separator: " ")
            guard fields.count == 2 else { throw OpusError.badArgument }
            let hash = try XCTUnwrap(UInt32(fields[0], radix: 16))
            let draws = try XCTUnwrap(Int(fields[1]))
            return (hash: hash, recoveryDraws: draws)
        }
        guard reference.count == 200 else { return XCTFail("Expected five encoders with 40 settings each") }
        var random = UpstreamRandom()
        func pick<T>(_ choices: [T]) -> T {
            // RAND_SAMPLE reduces modulo the byte size of an array of C ints, then divides by sizeof(int).
            let intBytes = MemoryLayout<Int32>.size
            return choices[(Int(random.next()) % (choices.count * intBytes)) / intBytes]
        }
        for encoderIndex in 0..<(full ? 5 : 3) {
            let rate = pick([8000,12000,16000,24000,48000]), channels = pick([1,2])
            let app = pick([OpusApplication.audio,.voice,.restrictedLowDelay])
            var encoder = try OpusEncoder(sampleRate: rate,channels: channels,application: app)
            var decoder = try OpusDecoder(sampleRate: rate,channels: channels)
            for change in 0..<(full ? 40 : 6) {
                let bps = pick([6000,12000,16000,24000,32000,48000,64000,96000,510000,-1000,-1])
                try encoder.setRateControl(bps == -1000 ? .automatic : (bps == -1 ? .maximum : .bitsPerSecond(bps)))
                try encoder.setForcedChannels(pick([nil,nil,1,min(2,channels)]))
                encoder.variableBitrate = pick([false,true,true])
                encoder.constrainedVariableBitrate = pick([false,true,true])
                try encoder.setComplexity(pick(Array(0...10)))
                encoder.maximumBandwidth = pick([.narrow,.medium,.wide,.superwide,.full,.full])
                encoder.signal = pick([.automatic,.automatic,.voice,.music])
                encoder.inBandFEC = pick([false,false,true])
                try encoder.setExpectedLossPercent(pick([0,1,2,5]))
                try encoder.setLSBDepth(pick([8,24]))
                encoder.predictionDisabled = pick([false,false,true])
                encoder.discontinuousTransmission = pick([false,true])
                encoder.frameDuration = pick([.ms2_5,.ms5,.ms10,.ms20,.ms40,.ms60,.ms80,.ms100,.ms120])
                let n = try XCTUnwrap(encoder.frameDuration.samples(at: rate))
                let controls = [
                    rate, channels, Int(app.rawValue), bps, encoder.forcedChannels ?? -1000,
                    encoder.variableBitrate ? 1 : 0, encoder.constrainedVariableBitrate ? 1 : 0,
                    encoder.complexity, Int(encoder.maximumBandwidth.rawValue), Int(encoder.signal.rawValue),
                    encoder.inBandFEC ? 1 : 0, encoder.expectedLossPercent, encoder.lsbDepth,
                    encoder.predictionDisabled ? 1 : 0, encoder.discontinuousTransmission ? 1 : 0, n
                ]
                var settingsHash: UInt32 = 2166136261
                for value in controls { settingsHash = (settingsHash ^ UInt32(truncatingIfNeeded: value)) &* 16777619 }
                #if DRED
                try encoder.setRedundancyDuration(random.controlValue(modulo: 101))
                settingsHash = (settingsHash ^ UInt32(encoder.redundancyDuration)) &* 16777619
                #endif
                let expected = reference[40*encoderIndex+change]
                if full || (encoderIndex == 0 && change == 0) {
                    XCTAssertEqual(settingsHash, expected.hash, "Controls for encoder \(encoderIndex), change \(change)")
                }
                let frames = full ? 240000 : 3*n+2880
                let input = music(frames: frames,random: &random)
                #if DRED
                var recoveryRandom = random
                #endif
                var offset = 0
                repeat {
                    let pcm = Array(input[offset*channels..<(offset+n)*channels])
                    let data: [UInt8]
                    do { data = try encoder.encode(pcm,maximumBytes: 1500) }
                    catch {
                        XCTFail("Encoder failed at sample "+String(offset)+", rate "+String(rate)+", channels "+String(channels)+", bitrate "+String(bps)+", frame size "+String(n)+", VBR "+String(encoder.variableBitrate)+", error "+String(describing: error))
                        return
                    }
                    XCTAssertLessThanOrEqual(data.count,1500)
                    #if DRED
                    if let redundancy = try OpusRedundancy.parse(data,maximumSamples: 48000,sampleRate: 48000),
                       redundancy.sampleCount >= n && recoveryRandom.next()&1 == 1 {
                        XCTAssertEqual(try decoder.recoverFloat(samples: n,redundancy: redundancy,offset: n).count,n*channels)
                    }
                    #endif
                    XCTAssertEqual(try decoder.decodeInt16(data).count,n*channels)
                    XCTAssertEqual(decoder.finalRange,encoder.finalRange,"rate \(rate), channels \(channels), bitrate \(bps), frame size \(n), offset \(offset), TOC \(data[0])")
                    offset += n
                } while offset < frames-(full ? 5760 : n)
                #if DRED
                if full {
                    // Keep the next control and PCM inputs on the reference sequence even when
                    // Swift and C transmit redundancy on different frames.
                    for _ in 0..<expected.recoveryDraws { _ = random.next() }
                } else {
                    random = recoveryRandom
                }
                #endif
            }
        }
    }

    private func randomPadding(_ packet: [UInt8], streams: Int, random: inout UpstreamRandom) throws -> [UInt8] {
        var data = packet
        if random.next() & 3 == 0 { data = try OpusPacket.pad(data,to: data.count+1,streams: streams) }
        if random.next() & 7 == 0 { data = try OpusPacket.pad(data,to: data.count+256,streams: streams) }
        if random.next() & 3 == 0 { data = try OpusPacket.unpad(data,streams: streams) }
        return data
    }

    // run_test1: all thirteen fullband settings in VBR, constrained VBR and CBR.
    func testForcedModesAndRateControls() throws {
        let rates = [6000,12000,48000,16000,32000,48000,64000,512000,13000,24000,48000,64000,96000]
        let sizes = [1920,960,480,960,960,960,480,2880,2880,960,480,240,120]
        var random = UpstreamRandom()
        let samples = full ? 480000 : 12000
        let input = music(frames: samples,random: &random)
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 2,application: .voice)
        var decoder = try OpusDecoder(sampleRate: 48000,channels: 2)
        var recovery = decoder, mono = try OpusDecoder(sampleRate: 48000,channels: 1)
        for rc in 0..<3 {
            encoder.variableBitrate = rc < 2
            encoder.constrainedVariableBitrate = rc == 1
            encoder.inBandFEC = rc == 0
            #if DRED
            try encoder.setRedundancyDuration(random.controlValue(modulo: 101))
            #endif
            for (index,baseRate) in rates.enumerated() {
                encoder.forcedMode = index < 3 ? .silk : (index < 7 ? .hybrid : .celt)
                try encoder.setBitrate(baseRate+Int(random.next())%baseRate)
                try encoder.setForcedChannels(baseRate >= 64000 ? 2 : 1)
                let bands: [OpusBandwidth] = index < 3 ? [.narrow,.medium,.wide] :
                    (index < 7 ? [.superwide,.full] : [.narrow,.wide,.superwide,.full])
                let n = sizes[index]
                var position = 0, frame = 0
                repeat {
                    if random.next() & 255 == 0 { encoder.reset(); decoder.reset() }
                    if random.next() % 50 == 0 { decoder.reset() }
                    encoder.requestedBandwidth = bands[Int(random.next())%bands.count]
                    encoder.discontinuousTransmission = random.next() & 1 != 0
                    try encoder.setComplexity((frame >> 2)%11)
                    try encoder.setExpectedLossPercent(Int((random.next() & 15) & (random.next()%15)))
                    let bytes = try encoder.encode(Array(input[2*position..<2*(position+n)]),maximumBytes: 1500)
                    XCTAssertLessThanOrEqual(bytes.count,1500)
                    let packet = try randomPadding(bytes,streams: 1,random: &random)
                    XCTAssertEqual(try decoder.decodeInt16(packet).count,2*n)
                    XCTAssertEqual(encoder.finalRange,decoder.finalRange,"rate control \(rc), setting \(index), frame \(frame), TOC \(bytes[0]), length \(bytes.count)")
                    _ = try recovery.recoverInt16(samples: n,from: packet)
                    if random.next() & 3 == 0 { _ = try mono.recoverInt16(samples: 5760) }
                    else { XCTAssertEqual(try mono.decodeInt16(packet).count,n) }
                    position += n; frame += 1
                } while full ? position < samples-5760 : frame < 3
            }
        }
    }

    // run_test1: dual mono at 8 kHz with 48 kHz output and a muted third channel.
    func testDualMonoModeAndRateChanges() throws {
        let baseRates = [4000,12000,32000,8000,16000,32000,48000,88000]
        let sizes = [160,160,80,160,160,80,40,20]
        var random = UpstreamRandom()
        let input = music(frames: 40000,random: &random)
        let layout = try OpusChannelLayout(streams: 2,coupledStreams: 0,mapping: [0,1])
        var encoder = try MultistreamEncoder(sampleRate: 8000,layout: layout,bitrate: 16000,application: .audio)
        var stereo = try MultistreamDecoder(sampleRate: 48000,streams: 2,coupledStreams: 0,mapping: [0,1])
        var recovery = try MultistreamDecoder(sampleRate: 48000,streams: 2,coupledStreams: 0,mapping: [0,1,255])
        for rc in 0..<3 {
            encoder.variableBitrate = rc < 2
            encoder.constrainedVariableBitrate = rc == 1
            for j in 0..<16 {
                let k = j%8, n = sizes[k]
                try encoder.setBitrate(baseRates[k]+Int(random.next())%baseRates[k])
                try encoder.configureStreams {
                    $0.forcedMode = j < 8 ? .silk : .celt
                    $0.inBandFEC = rc == 0 && j == 1
                }
                var position = 0, frame = 0
                repeat {
                    if random.next() & 255 == 0 { encoder.reset(); stereo.reset() }
                    let loss = Int((random.next() & 15) & (random.next()%15))
                    let disable = random.next() & 15 < 4
                    try encoder.configureStreams {
                        $0.predictionDisabled = disable
                        try $0.setComplexity((frame >> 2)%11)
                        try $0.setExpectedLossPercent(loss)
                    }
                    let bytes = try encoder.encode(Array(input[2*position..<2*(position+n)]),maximumBytes: 1500)
                    let packet = try randomPadding(bytes,streams: 2,random: &random)
                    XCTAssertEqual(try stereo.decodeInt16(packet).count,12*n)
                    XCTAssertEqual(stereo.finalRange,encoder.finalRange)
                    let concealed = try recovery.recoverInt16(samples: 6*n,from: random.next() & 63 == 0 ? nil : packet)
                    XCTAssertEqual(concealed.count,18*n)
                    XCTAssertTrue(stride(from: 2,to: concealed.count,by: 3).allSatisfy { concealed[$0] == 0 })
                    position += n; frame += 1
                } while full ? position < 40000-5760 : frame < 3
            }
        }
    }

    // The order-two de Bruijn sequence visits every ordered pair of frame sizes.
    func testFrameSizeSwitching() throws {
        let sizes = [2880,1920,120,240,480,960]
        var schedule = [Int]()
        for first in sizes.indices {
            schedule.append(first)
            for second in sizes.indices where second > first { schedule += [first,second] }
        }
        XCTAssertEqual(schedule.count,36)
        var random = UpstreamRandom()
        let source = music(frames: full ? 1440000 : 12000,random: &random)
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 2,bitrate: 512000,application: .voice)
        encoder.variableBitrate = true
        var decoders = try [48000,24000,16000,12000,8000].flatMap { rate in
            try [2,1].map { try OpusDecoder(sampleRate: rate,channels: $0) }
        }
        var index = Int(random.next()%31), position = 0, hold = full ? 100 : 1, frames = 0, rate = 512000
        repeat {
            let n = sizes[schedule[index]], offset = position%(source.count/2-5760)
            try encoder.setBitrate(rate)
            let packet = try encoder.encode(Array(source[2*offset..<2*(offset+n)]),maximumBytes: 1500)
            let peer = Int(random.next()%9)+1
            for d in [0,peer] {
                XCTAssertEqual(try decoders[d].decodeInt16(packet).count,n*decoders[d].sampleRate/48000*decoders[d].channels)
                XCTAssertEqual(decoders[d].finalRange,encoder.finalRange)
            }
            hold -= 1
            if hold == 0 {
                index = (index+1)%36
                let next = sizes[schedule[index]]
                hold = full ? (next == 480 || next == 960 ? (2880/next)*Int(random.next()%19+1) :
                                  Int(random.next())%(2880/next)+1) : 1
            }
            position += n; frames += 1
            rate = (Int(random.next()%508000)+4000+rate)/2
        } while full ? position < 5760000 : frames <= 36
    }
}
