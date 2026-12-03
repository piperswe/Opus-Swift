// Port of tests/test_opus_decode.c and tests/test_opus_common.h, Opus 1.5.2.
import Foundation
import XCTest
@testable import Opus

struct UpstreamRandom {
    private var z: UInt32, w: UInt32
    init(_ seed: UInt32 = 42) { z = seed; w = seed }
    mutating func next() -> UInt32 {
        z = 36969*(z & 65535)+(z >> 16)
        w = 18000*(w & 65535)+(w >> 16)
        return (z << 16) &+ w
    }

    mutating func controlValue(modulo bound: UInt32) -> Int {
        // __opus_check_int evaluates an inline fast_rand() once to check its type and again for its value.
        _ = next()
        return Int(next() % bound)
    }
}

private let rates = [48000,24000,16000,12000,8000]
private let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"

final class UpstreamDecoderTests: XCTestCase {
    private func decoders() throws -> [OpusDecoder] {
        try rates.flatMap { rate in try [1,2].map { try OpusDecoder(sampleRate: rate,channels: $0) } }
    }

    private func varyComplexity(_ decoder: inout OpusDecoder, using random: inout UpstreamRandom) throws {
        #if DeepPLC
        try decoder.setComplexity(random.controlValue(modulo: 11))
        #endif
    }

    func testFreshDecoderLossDurationAndReset() throws {
        var random = UpstreamRandom()
        for var decoder in try decoders() {
            let size = decoder.sampleRate/400
            for _ in 0..<2 {
                try varyComplexity(&decoder, using: &random)
                XCTAssertEqual(try decoder.recoverInt16(samples: size),Array(repeating: 0,count: size*decoder.channels))
                XCTAssertEqual(decoder.lastPacketDuration,size)
                XCTAssertThrowsError(try decoder.recoverFloat(samples: size+2))
                decoder.reset()
                XCTAssertEqual(decoder.lastPacketDuration,0)
            }
        }
    }

    func testTwoBytePayloadsAndSixLosses() throws {
        var states = try decoders(), random = UpstreamRandom()
        for mode in 0..<64 {
            let toc = UInt8(mode << 2), header = PacketHeader(toc: toc)
            XCTAssertEqual(header.channels,(mode & 1)+1)
            for j in stride(from: 0,to: 256,by: full ? 1 : 61) {
                try check([toc,UInt8(j),255],with: &states, random: &random)
            }
            for i in states.indices {
                let duration = header.samplesPerFrame(at: Int32(states[i].sampleRate))
                for _ in 0..<6 {
                    try varyComplexity(&states[i], using: &random)
                    let pcm = try states[i].recoverInt16(samples: duration)
                    XCTAssertEqual(pcm.count,duration*states[i].channels)
                    XCTAssertEqual(states[i].lastPacketDuration,duration)
                }
                let short = states[i].sampleRate/400
                if duration != short {
                    let pcm = try states[i].recoverInt16(samples: short)
                    XCTAssertEqual(pcm.count, short*states[i].channels)
                    XCTAssertEqual(states[i].lastPacketDuration, short)
                }
            }
        }
    }

    func testThreeBytePayloadRangeChecksums() throws {
        var rng = UpstreamRandom(), decoder = try OpusDecoder(sampleRate: 16000,channels: 1)
        let selected = Int(rng.next()%4)
        let silk = Int(rng.next()%3)
        let cases: [(mode: Int,checksum: UInt32)] = [
            ([16,20,24,28][selected],[116290185,2172123586,2172123586,2172123586][selected]),
            ([0,4,8][silk],[3285687739,1481572662,694350475][silk])
        ]
        for item in cases {
            var checksum: UInt32 = 0
            for word in 0..<(full ? 65536 : 256) {
                _ = try decoder.decodeInt16([UInt8(item.mode << 3),UInt8(word >> 8),UInt8(truncatingIfNeeded: word),255])
                checksum &+= decoder.finalRange
            }
            if full { XCTAssertEqual(checksum,item.checksum) }
        }
    }

    private func check(_ bytes: [UInt8], with states: inout [OpusDecoder], random: inout UpstreamRandom) throws {
        let header = PacketHeader(toc: bytes[0])
        var range: UInt32?
        for i in states.indices {
            try varyComplexity(&states[i], using: &random)
            let samples = try states[i].decodeInt16(bytes)
            let frames = header.samplesPerFrame(at: Int32(states[i].sampleRate))
            if samples.count != frames*states[i].channels || states[i].lastPacketDuration != frames ||
                (range != nil && range != states[i].finalRange) {
                XCTFail("Decoder disagreement for TOC \(bytes[0]), \(bytes.count) bytes at \(states[i].sampleRate) Hz")
                return
            }
            range = states[i].finalRange
        }
    }

    func testRandomSizesInEveryMode() throws {
        var states = try decoders(), random = UpstreamRandom()
        let skip = Int(random.next()%7)
        for mode in 0..<64 {
            for size in stride(from: 2+skip,to: 1275,by: full ? 4 : 317) {
                let body = (0..<size).map { _ in UInt8(truncatingIfNeeded: random.next()) }
                try check([UInt8(mode << 2)]+body,with: &states, random: &random)
            }
        }
    }

    func testModePairsAndRecovery() throws {
        var states = try decoders(), rng = UpstreamRandom()
        var sequence = [Int](), t = [0,0,0]
        func visit(_ x: Int,_ y: Int) {
            if x > 2 {
                if y < 3 { sequence += t[1...y] }
                return
            }
            t[x] = t[x-y]; visit(x+1,y)
            for i in (t[x-y]+1)..<64 { t[x] = i; visit(x+1,x) }
        }
        visit(1,1)
        sequence.reverse()
        XCTAssertEqual(sequence.count,4096)
        let packetLength = (Int(rng.next()%18)+3)*8 + Int(rng.next()%7)+3
        for mode in sequence.prefix(full ? 4096 : 80) {
            let bytes = [UInt8(mode << 2)] + (0..<packetLength).map { _ in UInt8(truncatingIfNeeded: rng.next() | rng.next()) }
            var backup = states[0]
            let duration = PacketHeader(toc: bytes[0]).samplesPerFrame(at: 48000)
            XCTAssertEqual(try backup.recoverInt16(samples: duration,from: bytes).count,duration)
            backup = states[0]
            XCTAssertEqual(try backup.recoverInt16(samples: 5760).count,5760)
            try check(bytes,with: &states, random: &rng)
        }
        var state = states[Int(rng.next()%4)]
        for mode in sequence.prefix(full ? 4096 : 16) {
            for _ in 0..<10 {
                try varyComplexity(&state, using: &rng)
                let payload = (0..<packetLength).map { _ in UInt8(truncatingIfNeeded: rng.next() | rng.next()) }
                _ = try state.decodeFloat([UInt8(mode << 2)]+payload)
            }
        }
        var fixed = UpstreamRandom(140441), chosen = try OpusDecoder(sampleRate: 48000,channels: 1)
        let packet = [UInt8(25 << 2)] + (1..<157).map { _ in UInt8(truncatingIfNeeded: fixed.next()) }
        XCTAssertEqual(try chosen.decodeInt16(packet).count,480)
    }

    func testSoftClipSlicesAndChannels() throws {
        let input = (0..<1024).map { Float($0 & 255)/32-4 }
        var memory = [Float](repeating: 0,count: 8)
        for start in 0..<1024 {
            var x = input
            try x.withUnsafeMutableBufferPointer { samples in
                try memory.withUnsafeMutableBufferPointer {
                    try SoftClipper.process(.init(rebasing: samples[start...]),memory: .init(rebasing: $0[..<1]))
                }
            }
            XCTAssertTrue(x[start...].allSatisfy { abs($0) <= 1 })
        }
        for n in 1...8 {
            var x = Array(input.prefix(1024/n*n)), clip = try SoftClipper(channels: n)
            try clip.process(&x)
            XCTAssertTrue(x.allSatisfy { abs($0) <= 1 })
        }
    }
}
