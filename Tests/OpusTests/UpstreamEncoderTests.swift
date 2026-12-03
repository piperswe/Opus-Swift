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
        var random = UpstreamRandom()
        try changingSettings(random: &random, standalone: true)
    }

    private func changingSettings(random: inout UpstreamRandom, standalone: Bool) throws {
        #if DRED
        let fixture = "dred-encoder-settings"
        #else
        let fixture = "encoder-settings"
        #endif
        #if FixedPoint && DRED
        // The release supports the fixed and neural scalar reference configurations separately.
        let checkInputs = standalone && full
        #else
        let checkInputs = full
        #endif
        let resource = standalone ? fixture : "program-"+fixture
        let url = try XCTUnwrap(Bundle.module.url(forResource: resource, withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let reference = try rows.map { row in
            let fields = row.split(separator: " ")
            guard fields.count == 2 else { throw OpusError.badArgument }
            let hash = try XCTUnwrap(UInt32(fields[0], radix: 16))
            let draws = try XCTUnwrap(Int(fields[1]))
            return (hash: hash, recoveryDraws: draws)
        }
        guard reference.count == 200 else { return XCTFail("Expected five encoders with 40 settings each") }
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
                if checkInputs || (standalone && encoderIndex == 0 && change == 0) {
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
                    var referenceRandom = random
                    for _ in 0..<expected.recoveryDraws { _ = referenceRandom.next() }
                    #if !FixedPoint
                    XCTAssertEqual(recoveryRandom.state, referenceRandom.state, "DRED recovery draws for encoder \(encoderIndex), change \(change)")
                    #endif
                    // The standalone corpus holds subsequent PCM and controls fixed for both arithmetic builds.
                    random = standalone ? referenceRandom : recoveryRandom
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

    // run_test1 shares its PCM, random stream, encoder and decoders between phases.
    func testEncoderModeRateAndFrameSizeSequence() throws {
        var random = UpstreamRandom()
        try encoderSequence(random: &random, simulateBitErrors: false)
    }

    func testUpstreamEncoderProgram() throws {
        var random = UpstreamRandom()
        try encoderSequence(random: &random, simulateBitErrors: true)
        try changingSettings(random: &random, standalone: false)
        if full {
            #if !DRED
            XCTAssertEqual(random.state, 0x81454d322b38e906)
            #elseif !FixedPoint
            XCTAssertEqual(random.state, 0x23fe23551267f719)
            #endif
        }
    }

    private func encoderSequence(random: inout UpstreamRandom, simulateBitErrors: Bool) throws {
        XCTAssertEqual(random.next() % 65535, 0x3a66)
        let input = music(frames: full ? 1_440_000 : 12_000, random: &random)
        var encoder = try OpusEncoder(sampleRate: 48000, channels: 2, application: .voice)
        var decoder = try OpusDecoder(sampleRate: 48000, channels: 2)
        var peers = try [48000,24000,16000,12000,8000].flatMap { rate in
            try [2,1].map { try OpusDecoder(sampleRate: rate, channels: $0) }
        }
        if full { XCTAssertEqual(random.state, 0x1aa9a74a42b162d7) }
        try forcedModes(input, random: &random, encoder: &encoder, decoder: &decoder, peers: &peers)
        if full { XCTAssertEqual(random.state, 0x329ff32d344190fd) }
        encoder.forcedMode = nil
        try encoder.setForcedChannels(nil)
        encoder.inBandFEC = false
        encoder.discontinuousTransmission = false
        try dualMono(input, random: &random)
        if full { XCTAssertEqual(random.state, 0x2b231bbe0ec7f739) }
        try frameSizeSwitching(input, random: &random, encoder: &encoder, decoder: &decoder,
                               peers: &peers, simulateBitErrors: simulateBitErrors)
        if full { XCTAssertEqual(random.state, simulateBitErrors ? 0x76ec2e720bd5d81d : 0x44b222c903bcf0de) }
    }

    // The C control macro evaluates the whole packet-loss expression twice.
    private func packetLoss(_ random: inout UpstreamRandom) -> Int {
        _ = random.next()
        _ = random.next()
        return Int((random.next() & 15) & (random.next() % 15))
    }

    private func forcedModes(_ input: [Int16], random: inout UpstreamRandom, encoder: inout OpusEncoder,
                             decoder: inout OpusDecoder, peers: inout [OpusDecoder]) throws {
        let rates = [6000,12000,48000,16000,32000,48000,64000,512000,13000,24000,48000,64000,96000]
        let sizes = [1920,960,480,960,960,960,480,2880,2880,960,480,240,120]
        for rc in 0..<3 {
            encoder.variableBitrate = rc < 2
            encoder.constrainedVariableBitrate = rc == 1
            encoder.inBandFEC = rc == 0
            #if DRED
            try encoder.setRedundancyDuration(random.controlValue(modulo: 101))
            #endif
            for (index,baseRate) in rates.enumerated() {
                let bitrate = baseRate + Int(random.next()) % baseRate
                let bands: [OpusBandwidth] = index < 3 ? [.narrow,.medium,.wide] :
                    (index < 7 ? [.superwide,.full] : [.narrow,.full,.wide,.superwide,.full])
                let n = sizes[index]
                var position = 0, frame = 0
                repeat {
                    if random.next() & 255 == 0 {
                        encoder.reset()
                        decoder.reset()
                        if random.next() & 1 != 0 { peers[Int(random.next() & 1)].reset() }
                    }
                    if random.next() & 127 == 0 { peers[Int(random.next() & 1)].reset() }
                    if random.next() % 10 == 0 { try encoder.setComplexity(Int(random.next() % 11)) }
                    if random.next() % 50 == 0 { decoder.reset() }
                    encoder.inBandFEC = rc == 0
                    encoder.forcedMode = index < 3 ? .silk : (index < 7 ? .hybrid : .celt)
                    encoder.discontinuousTransmission = random.controlValue(modulo: 2) != 0
                    try encoder.setBitrate(bitrate)
                    try encoder.setForcedChannels(baseRate >= 64000 ? 2 : 1)
                    try encoder.setComplexity((frame >> 2)%11)
                    try encoder.setExpectedLossPercent(packetLoss(&random))
                    encoder.requestedBandwidth = bands[Int(random.next()) % bands.count]
                    let bytes = try encoder.encode(Array(input[2*position..<2*(position+n)]),maximumBytes: 1500)
                    XCTAssertLessThanOrEqual(bytes.count,1500)
                    let packet = try randomPadding(bytes,streams: 1,random: &random)
                    XCTAssertEqual(try decoder.decodeInt16(packet).count,2*n)
                    XCTAssertEqual(encoder.finalRange,decoder.finalRange,"rate control \(rc), setting \(index), frame \(frame)")
                    let recovered = random.next() & 3 != 0 ? try peers[0].recoverInt16(samples: n, from: packet)
                                                           : try peers[0].decodeInt16(packet)
                    XCTAssertEqual(recovered.count, 2*n)
                    let loss = random.next() & 3 == 0
                    let fec = random.next() & 7 != 0
                    let mono = loss || fec ? try peers[1].recoverInt16(samples: 5760, from: loss ? nil : packet)
                                           : try peers[1].decodeInt16(packet)
                    XCTAssertGreaterThanOrEqual(mono.count, 120)
                    position += n
                    frame += 1
                } while full ? position < 480000-5760 : frame < 3
            }
        }
    }

    private func dualMono(_ input: [Int16], random: inout UpstreamRandom) throws {
        let baseRates = [4000,12000,32000,8000,16000,32000,48000,88000]
        let sizes = [160,160,80,160,160,80,40,20]
        let layout = try OpusChannelLayout(streams: 2,coupledStreams: 0,mapping: [0,1])
        var encoder = try MultistreamEncoder(sampleRate: 8000,layout: layout,bitrate: 16000,application: .audio)
        var stereo = try MultistreamDecoder(sampleRate: 48000,streams: 2,coupledStreams: 0,mapping: [0,1])
        var recovery = try MultistreamDecoder(sampleRate: 48000,streams: 2,coupledStreams: 0,mapping: [0,1,255])
        var predictionDisabled = false
        for rc in 0..<3 {
            encoder.variableBitrate = rc < 2
            encoder.constrainedVariableBitrate = rc == 1
            for j in 0..<16 {
                let k = j%8, n = sizes[k]
                try encoder.setBitrate(baseRates[k]+Int(random.next())%baseRates[k])
                let dtx = random.controlValue(modulo: 2) != 0
                try encoder.configureStreams {
                    $0.forcedMode = j < 8 ? .silk : .celt
                    $0.inBandFEC = rc == 0 && j == 1
                    $0.discontinuousTransmission = dtx
                }
                var position = 0, frame = 0
                repeat {
                    predictionDisabled = random.controlValue(modulo: 16) < (predictionDisabled ? 11 : 4)
                    let loss = packetLoss(&random)
                    try encoder.configureStreams {
                        $0.predictionDisabled = predictionDisabled
                        try $0.setComplexity((frame >> 2)%11)
                        try $0.setExpectedLossPercent(loss)
                    }
                    if random.next() & 255 == 0 {
                        encoder.reset()
                        stereo.reset()
                        if random.next() & 3 != 0 { recovery.reset() }
                    }
                    if random.next() & 255 == 0 { recovery.reset() }
                    let bytes = try encoder.encode(Array(input[2*position..<2*(position+n)]),maximumBytes: 1500)
                    let packet = try randomPadding(bytes,streams: 2,random: &random)
                    XCTAssertEqual(try stereo.decodeInt16(packet).count,12*n)
                    XCTAssertEqual(stereo.finalRange,encoder.finalRange)
                    let missing = random.next() & 63 == 0
                    let fec = random.next() & 3 != 0
                    let concealed = missing || fec ? try recovery.recoverInt16(samples: 6*n, from: missing ? nil : packet)
                                                   : try recovery.decodeInt16(packet)
                    XCTAssertEqual(concealed.count,18*n)
                    XCTAssertTrue(stride(from: 2,to: concealed.count,by: 3).allSatisfy { concealed[$0] == 0 })
                    position += n
                    frame += 1
                } while full ? position < 40000-5760 : frame < 3
            }
        }
    }

    private func frameSizeSwitching(_ source: [Int16], random: inout UpstreamRandom, encoder: inout OpusEncoder,
                                    decoder: inout OpusDecoder, peers: inout [OpusDecoder], simulateBitErrors: Bool) throws {
        let sizes = [2880,1920,120,240,480,960]
        var schedule = [Int]()
        for first in sizes.indices {
            schedule.append(first)
            for second in sizes.indices where second > first { schedule += [first,second] }
        }
        schedule.reverse() // debruijn2 fills the release output buffer backwards.
        var index = Int(random.next()%31), position = 0, hold = full ? 100 : 1, frames = 0, rate = 512000
        repeat {
            let n = sizes[schedule[index]], offset = position%(source.count/2-5760)
            try encoder.setBitrate(rate)
            let packet = try encoder.encode(Array(source[2*offset..<2*(offset+n)]),maximumBytes: 1500)
            XCTAssertEqual(try decoder.decodeInt16(packet).count,2*n)
            XCTAssertEqual(decoder.finalRange,encoder.finalRange)
            let missing = random.next() & 1023 == 0
            var received = packet
            if simulateBitErrors && !missing {
                let payload = try OpusPacket(packet).payloadOffset
                for byte in payload..<received.count {
                    for bit in 0..<8 where random.next() & 1023 == 0 { received[byte] ^= 1 << bit }
                }
            }
            let peer = Int(random.next()%9)+1
            for d in [0,peer] {
                if missing {
                    let pcm = try peers[d].recoverInt16(samples: 5760)
                    XCTAssertEqual(pcm.count,5760*peers[d].channels)
                } else {
                    let pcm = try peers[d].decodeInt16(received)
                    XCTAssertEqual(pcm.count,n*peers[d].sampleRate/48000*peers[d].channels)
                }
            }
            if !missing { XCTAssertEqual(peers[0].finalRange, peers[peer].finalRange) }
            hold -= 1
            if hold == 0 {
                index = (index+1)%36
                let next = sizes[schedule[index]]
                hold = full ? (next == 480 || next == 960 ? (2880/next)*Int(random.next()%19+1) :
                                  Int(random.next())%(2880/next)+1) : 1
            }
            position += n
            frames += 1
            rate = (Int(random.next()%508000)+4000+rate)/2
        } while full ? position < 5760000 : frames <= 36
        if full { XCTAssertEqual(frames, simulateBitErrors ? 9704 : 9616) }
    }
}
