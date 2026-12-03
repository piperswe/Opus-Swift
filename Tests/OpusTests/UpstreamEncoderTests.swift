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
        func pick<T>(_ choices: [T]) -> T { choices[Int(random.next()) % choices.count] }
        for _ in 0..<(full ? 5 : 3) {
            let rate = pick([8000,12000,16000,24000,48000]), channels = pick([1,2])
            let app = pick([OpusApplication.audio,.voice,.restrictedLowDelay])
            var encoder = try OpusEncoder(sampleRate: rate,channels: channels,application: app)
            var decoder = try OpusDecoder(sampleRate: rate,channels: channels)
            for _ in 0..<(full ? 40 : 6) {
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
                #if DRED
                try encoder.setRedundancyDuration(Int(random.next()%101))
                #endif
                let frames = full ? 240000 : 3*n+2880
                let input = music(frames: frames,random: &random)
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
                       redundancy.sampleCount >= n && random.next()&1 == 1 {
                        XCTAssertEqual(try decoder.recoverFloat(samples: n,redundancy: redundancy,offset: n).count,n*channels)
                    }
                    #endif
                    XCTAssertEqual(try decoder.decodeInt16(data).count,n*channels)
                    XCTAssertEqual(decoder.finalRange,encoder.finalRange)
                    offset += n
                } while offset < frames-(full ? 5760 : n)
            }
        }
    }
}
