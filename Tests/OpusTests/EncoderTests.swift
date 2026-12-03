import Foundation
import XCTest
@testable import Opus

final class EncoderTests: XCTestCase {
    #if FixedPoint
    private let fixturePrefix = "fixed-"
    #else
    private let fixturePrefix = ""
    #endif

    func testWidebandSpeechAgainstScalarReference() throws {
        try compareSpeechCorpus("unvoiced", periodic: false)
        try compareSpeechCorpus("voiced", periodic: true)
    }

    func testInBandRedundancyAgainstScalarReference() throws {
        try compareSpeechCorpus("redundant-speech", periodic: true,fec: true)
    }

    func testLongPacketsWithRedundancy() throws {
        try compareSpeechCorpus("long-speech", periodic: true,fec: true,varied: true)
    }

    func testReducedDependencyAcrossSpeechSettings() throws {
        try compareSpeechCorpus("reduced-dependency", periodic: true, reducedDependency: true)
    }

    func testReducedDependencyClearsPendingInBandFEC() throws {
        try compareSpeechCorpus("speech-fec-reset", periodic: true, fec: true, reducedDependency: true)
    }

    private func compareSpeechCorpus(_ fixture: String, periodic: Bool, fec: Bool = false, varied: Bool = false, reducedDependency: Bool = false) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixturePrefix+fixture, withExtension: "bit", subdirectory: "Fixtures"))
        let data = [UInt8](try Data(contentsOf: url))
        var cursor = 0
        for channels in 1...2 {
            for vbr in [false,true] {
                for complexity in [0,10] {
                    var encoder = try OpusEncoder(sampleRate: 16000, channels: channels, bitrate: 24000*channels, application: .audio)
                    encoder.forcedMode = .silk; encoder.requestedBandwidth = .wide
                    encoder.variableBitrate = vbr; encoder.constrainedVariableBitrate = true
                    if fec { encoder.inBandFEC = true; try encoder.setExpectedLossPercent(25) }
                    try encoder.setComplexity(complexity)
                    var seed: UInt32 = 42
                    var position = 0
                    for frame in 0..<24 {
                        if reducedDependency { encoder.predictionDisabled = (8..<16).contains(frame) }
                        let samples = varied ? [320,640,960,1280,1600,1920][frame/4] : 320
                        var pcm = [Int16]()
                        for i in 0..<channels*samples {
                            seed = seed &* 1664525 &+ 1013904223
                            let noise = Int(Int16(truncatingIfNeeded: seed >> 16))
                            let time = position+i/channels
                            let saw = 160*(time%109-54)
                            pcm.append(Int16(periodic ? saw+noise/12 : noise/2))
                        }
                        position += samples
                        let size = data[cursor..<cursor+4].reduce(0) { ($0 << 8) | Int($1) }
                        let range = data[cursor+4..<cursor+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                        let expected = Array(data[cursor+8..<cursor+8+size])
                        let packet = try encoder.encode(pcm, maximumBytes: 1276)
                        let label = "frame \(frame), channels \(channels), VBR \(vbr), complexity \(complexity)"
                        XCTAssertEqual(packet, expected, label)
                        XCTAssertEqual(encoder.finalRange, range, label)
                        cursor += 8+size
                    }
                }
            }
        }
        XCTAssertEqual(cursor,data.count)
    }

    func testModeTransitionPacketsAgainstReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixturePrefix+"forced-modes", withExtension: "bit", subdirectory: "Fixtures"))
        let data = [UInt8](try Data(contentsOf: url))
        var cursor = 0
        var encoder = try OpusEncoder(sampleRate: 48000, channels: 2, bitrate: 20000, application: .audio)
        encoder.variableBitrate = true; encoder.constrainedVariableBitrate = true
        encoder.forcedMode = .silk; encoder.requestedBandwidth = .wide
        var seed: UInt32 = 42
        for frame in 0..<48 {
            if frame == 12 {
                try encoder.setBitrate(32000)
                encoder.forcedMode = .hybrid
                encoder.requestedBandwidth = .full
            } else if frame == 24 {
                try encoder.setBitrate(96000)
                encoder.forcedMode = .celt
            } else if frame == 36 {
                try encoder.setBitrate(24000)
                encoder.forcedMode = .silk
                encoder.requestedBandwidth = .wide
            }
            var pcm = [Int16]()
            for i in 0..<1920 {
                seed = seed &* 1664525 &+ 1013904223
                let saw = ((frame*960+i/2)%229-114)*96
                let noise = Int(seed >> 21)-1024
                pcm.append(Int16(saw+noise))
            }
            let size = data[cursor..<cursor+4].reduce(0) { ($0 << 8) | Int($1) }
            let range = data[cursor+4..<cursor+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let packet = try encoder.encode(pcm, maximumBytes: 1500)
            XCTAssertEqual(packet,Array(data[cursor+8..<cursor+8+size]), "frame \(frame)")
            XCTAssertEqual(encoder.finalRange,range, "frame \(frame)")
            cursor += 8+size
        }
        XCTAssertEqual(cursor,data.count)
    }

    func testStereoInputAcrossCodedChannelChanges() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixturePrefix+"channel-transition", withExtension: "bit", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        var encoder = try OpusEncoder(sampleRate: 48000, channels: 2, bitrate: 32000, application: .voice)
        try encoder.setComplexity(10)
        try encoder.setLSBDepth(16)
        encoder.variableBitrate = true
        var cursor = 0, position = 0
        for frame in 0..<61 {
            if frame == 16 { encoder.forcedMode = .celt }
            let size = frame < 17 ? 960 : (frame < 53 ? 120 : 480)
            var pcm = [Int16](repeating: 0, count: 2*size)
            for sample in pcm.indices where position+sample < 48000 {
                let i = position+sample
                let amplitude = i*117 + (i/2)*17
                pcm[sample] = Int16(amplitude%32000 - 16000)
            }
            position += pcm.count
            let packet = try encoder.encode(pcm, maximumBytes: 1500)
            let length = bytes[cursor..<cursor+4].reduce(0) { ($0 << 8) | Int($1) }
            let range = bytes[cursor+4..<cursor+8].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
            let expected = bytes[cursor+8..<cursor+8+length]
            guard packet.elementsEqual(expected), encoder.finalRange == range else {
                XCTFail("Packet or final range mismatch at frame \(frame), \(size) samples per channel")
                return
            }
            XCTAssertEqual(PacketHeader(toc: packet[0]).channels, (17..<53).contains(frame) ? 1 : 2)
            cursor += 8+length
        }
        XCTAssertEqual(cursor, bytes.count)
    }

    #if !FixedPoint
    func testCELTResidualAtFineEnergyBoundary() {
        let coarse = CoarseEnergy(coder: RangeEncoder(capacity: 100),
                                  old: [0, Float(bitPattern: 0xc0c55810)],
                                  target: [-3, Float(bitPattern: 0xc0372435)],
                                  bands: 0..<2, bandCount: 2, channels: 1, lm: 2,
                                  budget: 800, capacity: 100, intra: false)
        XCTAssertEqual(coarse.error[1], 7.0/256.0)
        XCTAssertEqual(Int((coarse.error[1]+0.5)*256), 135)
    }
    #endif

    func testCELTEnergiesWhenBandwidthExpands() throws {
        var encoder = try OpusEncoder(sampleRate: 16000, channels: 2, bitrate: 56000, application: .restrictedLowDelay)
        try encoder.setForcedChannels(2)
        var seed: UInt32 = 42
        try compareReferencePackets("bandwidth-transition", count: 32) { frame in
            encoder.requestedBandwidth = (8..<24).contains(frame) ? .narrow : .wide
            let pcm = (0..<160).map { _ -> Int16 in
                seed = seed &* 1664525 &+ 1013904223
                return Int16(Int(seed >> 16) - 32768)
            }
            let packet = try encoder.encode(pcm, maximumBytes: 1500)
            XCTAssertEqual(PacketHeader(toc: packet[0]).bandwidth, encoder.requestedBandwidth)
            return (packet, encoder.finalRange)
        }
    }

    func testStereoIntensityAfterMonoPackets() throws {
        var encoder = try OpusEncoder(sampleRate: 16000, channels: 2, bitrate: 12000, application: .restrictedLowDelay)
        try encoder.setComplexity(10)
        try encoder.setLSBDepth(16)
        try encoder.setForcedChannels(2)
        try compareReferencePackets("intensity-transition", count: 61) { frame in
            if frame == 16 { try encoder.setForcedChannels(1) }
            if frame == 32 {
                try encoder.setBitrate(16400)
                try encoder.setForcedChannels(2)
            }
            var pcm = [Int16](repeating: 0, count: 640)
            for index in pcm.indices {
                let position = frame * pcm.count + index
                let amplitude = 117 * position + 17 * (position / 2)
                pcm[index] = Int16(amplitude % 32000 - 16000)
            }
            let packet = try encoder.encode(pcm, maximumBytes: 1500)
            XCTAssertEqual(PacketHeader(toc: packet[0]).channels, (16..<32).contains(frame) ? 1 : 2)
            return (packet,encoder.finalRange)
        }
    }

    func testSilenceAndNoiseTransitionsAgainstReference() throws {
        try compareNarrowbandTransitions(rateSwitch: false)
    }

    func testMaximumRateCELTToLongSILKPackets() throws {
        try compareNarrowbandTransitions(rateSwitch: true)
    }

    private func compareNarrowbandTransitions(rateSwitch: Bool) throws {
        let fixture = rateSwitch ? "rate-switch" : "silence-transition"
        var encoder = try OpusEncoder(sampleRate: 8000, channels: 1, bitrate: 64000, application: .audio)
        try encoder.setComplexity(9)
        try encoder.setLSBDepth(8)
        encoder.variableBitrate = true
        encoder.constrainedVariableBitrate = true
        var seed: UInt32 = 42
        try compareReferencePackets(fixture, count: rateSwitch ? 96 : 300) { frame in
            var samples = 40
            if rateSwitch {
                let shortFrame = frame % 8 < 4
                samples = shortFrame ? 20 : [640,800,960][(frame / 8) % 3]
                try encoder.setRateControl(shortFrame ? .maximum : .bitsPerSecond(6000))
            }
            let input: [Int16] = (0..<samples).map { _ in
                seed = seed &* 1664525 &+ 1013904223
                return !rateSwitch && frame % 75 < 25 ? 0 : Int16(truncatingIfNeeded: seed >> 16)
            }
            let packet = try encoder.encode(input, maximumBytes: 1500)
            return (packet,encoder.finalRange)
        }
    }

    func testSILKRateChangeDuringLowpassTransition() throws {
        var encoder = try OpusEncoder(sampleRate: 48000, channels: 1, bitrate: 19000, application: .voice)
        encoder.forcedMode = .silk
        encoder.requestedBandwidth = .wide
        encoder.variableBitrate = true
        encoder.constrainedVariableBitrate = true
        try encoder.setComplexity(1)
        var seed: UInt32 = 42
        try compareReferencePackets("speech-active-filter", count: 80) { frame in
            if frame == 5 { encoder.requestedBandwidth = .narrow }
            if frame == 35 {
                encoder.variableBitrate = false
                try encoder.setBitrate(6000)
                encoder.predictionDisabled = true
            }
            let pcm = (0..<(frame < 35 ? 960 : 1920)).map { _ -> Int16 in
                seed = 1664525 &* seed &+ 1013904223
                return (7..<22).contains(frame) ? 0 : Int16(Int(seed >> 16)/3 - 10000)
            }
            let packet = try encoder.encode(pcm)
            return (packet, encoder.finalRange)
        }
    }

    func testSILKBandwidthChangeAtSixKilobits() throws {
        var encoder = try OpusEncoder(sampleRate: 12000, channels: 2, bitrate: 16000, application: .voice)
        try encoder.setForcedChannels(2)
        try encoder.setComplexity(4)
        encoder.signal = .voice
        encoder.requestedBandwidth = .medium
        encoder.variableBitrate = true
        encoder.constrainedVariableBitrate = true
        try compareReferencePackets("speech-bandwidth-switch", count: 220) { frame in
            if frame == 8 {
                try encoder.setBitrate(6000)
                encoder.requestedBandwidth = .narrow
            }
            var pcm = [Int16](repeating: 0, count: 480)
            for index in pcm.indices {
                let position = frame * pcm.count + index
                let phase = position % 123 - 61
                pcm[index] = Int16(phase * 7)
            }
            let packet = try encoder.encode(pcm)
            XCTAssertEqual(PacketHeader(toc: packet[0]).bandwidth, frame < 137 ? .medium : .narrow)
            return (packet,encoder.finalRange)
        }
    }

    private func compareReferencePackets(_ fixture: String, count: Int,
                                         encode: (Int) throws -> ([UInt8],UInt32)) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixturePrefix+fixture, withExtension: "bit", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        var cursor = 0
        for frame in 0..<count {
            let (packet,finalRange) = try encode(frame)
            guard cursor+8 <= bytes.count else { return XCTFail("Missing record for frame \(frame)") }
            let length = bytes[cursor..<cursor+4].reduce(0) { ($0 << 8) | Int($1) }
            let range = bytes[cursor+4..<cursor+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            cursor += 8
            guard cursor+length <= bytes.count, packet.elementsEqual(bytes[cursor..<cursor+length]), finalRange == range else {
                return XCTFail("Packet or final range mismatch at frame \(frame)")
            }
            cursor += length
        }
        XCTAssertEqual(cursor, bytes.count)
    }

    func testLowDelayCorpusAgainstReference() throws {
        try compareDemoCorpus("lowdelay-cbr", application: .restrictedLowDelay, bitrate: 96000)
    }

    func testHybridAudioCorpusAgainstReference() throws {
        try compareDemoCorpus("audio-cbr", application: .audio, bitrate: 32000)
    }

    func testVoiceCorpusAgainstReference() throws {
        try compareDemoCorpus("voip-cbr", application: .voice, bitrate: 20000)
    }

    #if DRED && !FixedPoint
    func testDeepRedundancyPacketsAgainstReference() throws {
        try compareDemoCorpus("voip-dred",application: .voice,bitrate: 32000) { encoder in
            encoder.variableBitrate = true
            try encoder.setRedundancyDuration(20)
            try encoder.setExpectedLossPercent(20)
        }
    }
    #endif

    private func compareDemoCorpus(_ fixture: String, application: OpusApplication, bitrate: Int,
                                   configure: (inout OpusEncoder) throws -> Void = { _ in }) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixturePrefix+fixture,withExtension: "bit",subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        var encoder = try OpusEncoder(sampleRate: 48000,channels: 2,bitrate: bitrate,application: application)
        try encoder.setComplexity(10)
        try configure(&encoder)
        var seed: UInt32 = 42, next = 0
        for frame in 0..<49 {
            var pcm = [Int16](repeating: 0,count: 1920)
            if frame < 48 {
                for i in pcm.indices {
                    seed = seed &* 1664525 &+ 1013904223
                    let saw = ((frame*960+i/2)%229-114)*96
                    pcm[i] = Int16(saw+Int(seed >> 21)-1024)
                }
            }
            let length = Int(data[next..<next+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            let range = data[next+4..<next+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let packet = try encoder.encode(pcm,maximumBytes: 1500)
            XCTAssertEqual(packet,Array(data[next+8..<next+8+length]),"frame \(frame)")
            XCTAssertEqual(encoder.finalRange,range,"frame \(frame)")
            next += 8+length
        }
        XCTAssertEqual(next,data.count)
    }

    func testMinimumPacketSizesAgainstUpstream() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "minimum-packets",withExtension: "txt",subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url,encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count,20)
        for line in lines {
            let fields = line.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), ch = try XCTUnwrap(Int(fields[1]))
            var hash: UInt32 = 2166136261
            for units in [1,2,4,8,16,24,32,40,48] {
                let n = rate/400*units
                for capacity in 1...2 {
                    var encoder = try OpusEncoder(sampleRate: rate,channels: ch,application: .audio)
                    encoder.variableBitrate = fields[2] == "1"
                    let pcm = [Int16](repeating: 0,count: ch*n)
                    if capacity == 1 && units == 40 {
                        XCTAssertThrowsError(try encoder.encode(pcm,maximumBytes: capacity)) {
                            XCTAssertEqual($0 as? OpusError,.bufferTooSmall)
                        }
                        hash = (hash ^ UInt32(bitPattern: OpusError.bufferTooSmall.rawValue)) &* 16777619
                        continue
                    }
                    let bytes = try encoder.encode(pcm,maximumBytes: capacity)
                    XCTAssertEqual(encoder.finalRange,0)
                    let packet = try OpusPacket(bytes)
                    let duration = packet.frames.count*packet.header.samplesPerFrame(at: Int32(rate))
                    XCTAssertEqual(duration,n)
                    for value in [UInt8(bytes.count)]+bytes { hash = (hash ^ UInt32(value)) &* 16777619 }
                }
            }
            XCTAssertEqual(hash,UInt32(fields[3],radix: 16))
        }
    }

    func testLowDelayPacketsAcrossRatesAndFrameSizes() throws {
        for rate in [8000,12000,16000,24000,48000] {
            for channels in 1...2 {
                for bitrate in [8000,24000,64000,192000] {
                    var enc = try OpusEncoder(sampleRate: rate,channels: channels,bitrate: bitrate)
                    var dec = try OpusDecoder(sampleRate: rate,channels: channels)
                    for duration in [1,2,4,8,8,4,2,1] {
                        let count = rate*duration/400
                        let pcm: [Float] = (0..<count*channels).map {
                            let time = Float($0/channels)/Float(rate)
                            let frequency = Float(439+($0%channels)*257)
                            return Float(0.3)*sin(2*Float.pi*frequency*time)
                        }
                        let packet = try enc.encode(pcm)
                        let decoded = try dec.decodeFloat(packet)
                        XCTAssertEqual(decoded.count,pcm.count)
                        XCTAssertTrue(decoded.allSatisfy(\.isFinite))
                        XCTAssertEqual(dec.finalRange,enc.finalRange,"\(rate)/\(channels) \(bitrate) \(duration)")
                    }
                }
            }
        }
    }

    func testSpeechHybridAndCELTTransitions() throws {
        var e = try OpusEncoder(sampleRate: 48000,channels: 2,bitrate: 20000,application: .audio)
        var d = try OpusDecoder(sampleRate: 48000,channels: 2)
        let pcm = (0..<1920).map { Float(0.25*sin(2*Double.pi*Double($0/2)*331/48000)) }
        var inspection = SILKDecoder(), lastMode: OpusMode?
        var directions = [Bool]()
        for (rate,mode) in [(20000,OpusMode.silk),(32000,.hybrid),(96000,.celt),(64000,.silk)] {
            try e.setBitrate(rate)
            e.forcedMode = mode
            e.requestedBandwidth = mode == .silk ? .wide : .full
            for index in 0..<4 {
                let bytes = try e.encode(pcm), packet = try OpusPacket(bytes)
                XCTAssertEqual(packet.header.mode,mode == .celt && index == 0 ? .hybrid : mode)
                if packet.header.mode != .celt {
                    if lastMode == .celt { inspection = SILKDecoder() }
                    let payload = packet.frames[0], hybrid = packet.header.mode == .hybrid
                    var coder = RangeDecoder(payload)
                    _ = inspection.decode(&coder, header: packet.header, outputRate: 48000, outputChannels: 2)
                    if coder.tell+(hybrid ? 37 : 17) <= 8*payload.count && (!hybrid || coder.decodeBit(logProbability: 12)) {
                        directions.append(coder.decodeBit(logProbability: 1))
                        let length = hybrid ? Int(coder.decodeUInt(total: 256))+2 : payload.count-(coder.tell+7)/8
                        XCTAssertGreaterThan(length, 2)
                    }
                }
                lastMode = packet.header.mode
                XCTAssertEqual(bytes.count,rate/400)
                let samples = try d.decodeFloat(bytes)
                XCTAssertEqual(samples.count,pcm.count)
                XCTAssertTrue(samples.allSatisfy(\.isFinite))
                XCTAssertGreaterThan(samples.map(abs).max()!,0.1)
                XCTAssertEqual(e.finalRange,d.finalRange)
            }
        }
        XCTAssertEqual(directions, [false,true])
    }

    func testEncoderFEC() throws {
        var e = try OpusEncoder(sampleRate: 16000,channels: 1,bitrate: 48000,application: .voice)
        e.inBandFEC = true
        try e.setExpectedLossPercent(20)
        let pcm = (0..<320).map { Float(0.3*sin(Double($0)*0.07)) }
        let initial = try e.encode(pcm)
        _ = try e.encode(pcm)
        let next = try e.encode(pcm)
        XCTAssertTrue(try OpusPacket(next).hasInBandFEC)
        var receiver = try OpusDecoder(sampleRate: 16000,channels: 1)
        _ = try receiver.decodeInt16(initial)
        var withoutFEC = receiver
        let recovered = try receiver.recoverInt16(samples: 320,from: next)
        XCTAssertNotEqual(recovered,try withoutFEC.recoverInt16(samples: 320))
        XCTAssertEqual(try receiver.decodeInt16(next).count,320)
        XCTAssertEqual(receiver.finalRange,e.finalRange)
    }

    func testLongPacketsAndVariableRate() throws {
        for mode in [OpusApplication.restrictedLowDelay,.voice] {
            var e = try OpusEncoder(sampleRate: 48000,channels: 1,bitrate: 64000,application: mode)
            var d = try OpusDecoder(sampleRate: 48000,channels: 1)
            for variable in [false,true] {
                e.variableBitrate = variable
                for ms in [40,60,80,100,120] {
                    let pcm = (0..<48*ms).map { Float(sin(Double($0)/19)*0.35) }
                    let bytes = try e.encode(pcm,maximumBytes: 1276)
                    XCTAssertLessThanOrEqual(bytes.count,1276)
                    XCTAssertEqual(try d.decodeFloat(bytes).count,48*ms)
                    XCTAssertEqual(e.finalRange,d.finalRange)
                }
            }
        }
    }

    func testSpeechDelayAgainstReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "speech-delay", withExtension: "txt", subdirectory: "Fixtures"))
        let cases = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(cases.count, 10)
        for row in cases {
            let fields = row.split(separator: " ").compactMap { Int($0) }
            let rate = fields[0], n = fields[1]*rate/1000, count = rate/2
            var encoder = try OpusEncoder(sampleRate: rate, channels: 1, bitrate: 40000, application: .audio)
            encoder.forcedMode = .silk
            encoder.requestedBandwidth = rate == 8000 ? .narrow : (rate == 12000 ? .medium : .wide)
            var decoder = try OpusDecoder(sampleRate: rate, channels: 1)
            var input = [Int16](), output = [Int16]()
            var seed: UInt32 = 42, a = 0, b = 0
            for _ in 0..<count {
                seed = seed &* 1664525 &+ 1013904223
                a += (Int(seed >> 17)-16384-a)*4000/rate
                b += (a-b)*4000/rate
                input.append(Int16(2*b))
            }
            for i in stride(from: 0, to: count, by: n) {
                let packet = try encoder.encode(Array(input[i..<i+n]))
                XCTAssertEqual(PacketHeader(toc: packet[0]).mode, .silk)
                output += try decoder.decodeInt16(packet)
            }
            var best = -1.0, lag = 0
            for delay in 0..<rate/80 {
                var xy = 0.0, xx = 0.0, yy = 0.0
                for i in rate/10..<count-rate/80 {
                    let x = Double(input[i]), y = Double(output[i+delay])
                    xx += x*x; xy += x*y; yy += y*y
                }
                let score = xy/sqrt(xx*yy)
                if score > best { best = score; lag = delay }
            }
            XCTAssertGreaterThan(best, 0.80, String(row))
            XCTAssertEqual(encoder.lookahead, fields[2])
            XCTAssertEqual(lag, fields[3], String(row))
        }
    }

    func testDelayAndSignalReconstruction() throws {
        var enc = try OpusEncoder(sampleRate: 48000,channels: 2,bitrate: 128000)
        var dec = try OpusDecoder(sampleRate: 48000,channels: 2)
        var input = [Float](), output = [Float]()
        for frame in 0..<25 {
            let pcm = (0..<1920).map { i -> Float in
                let t = Double(frame*960+i/2)/48000
                let frequency: Double = i.isMultiple(of: 2) ? 440 : 790
                return Float(0.2*sin(t*2*Double.pi*frequency)+0.08*sin(t*2*Double.pi*1455))
            }
            input += pcm
            output += try dec.decodeFloat(enc.encode(pcm))
        }
        let aligned = zip(input,output.dropFirst(2*enc.lookahead))
        var noise = 0.0, energy = 0.0
        for (x,y) in aligned { energy += Double(x*x); noise += Double((x-y)*(x-y)) }
        XCTAssertGreaterThan(10*log10(energy/noise),18)
    }

    func testSilenceAndRejectedFrameLeaveStateReusable() throws {
        var enc = try OpusEncoder(sampleRate: 48000,channels: 1)
        var dec = try OpusDecoder(sampleRate: 48000,channels: 1)
        let silence = [Int16](repeating: 0,count: 960)
        let packet = try enc.encode(silence)
        XCTAssertEqual(try dec.decodeInt16(packet),silence)
        XCTAssertEqual(enc.finalRange,dec.finalRange)
        var copy = enc
        XCTAssertThrowsError(try enc.encode([Float.nan]))
        XCTAssertEqual(try copy.encode(silence),try enc.encode(silence))
        enc.reset()
        XCTAssertEqual(try enc.encode(silence),packet)
    }
}
