import Foundation
import XCTest
@testable import Opus

private func fixture(_ name: String, _ ext: String) throws -> [UInt8] {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name,withExtension: ext,subdirectory: "Fixtures"))
    return try Array(Data(contentsOf: url))
}

private func corpus(_ name: String = "transitions") throws -> [(bytes: [UInt8], range: UInt32)] {
    let bytes = try fixture(name,"bit")
    var i = 0, records = [(bytes: [UInt8],range: UInt32)]()
    func word(_ start: Int) -> UInt32 { bytes[start..<start+4].reduce(0) { ($0 << 8) | UInt32($1) } }
    while i+8 <= bytes.count {
        let length = Int(word(i)), range = word(i+4)
        i += 8
        XCTAssertLessThanOrEqual(i+length,bytes.count)
        records.append((Array(bytes[i..<i+length]),range))
        i += length
    }
    XCTAssertEqual(i,bytes.count)
    return records
}

final class DecoderTests: XCTestCase {
    func testLossAcrossMultiplePackets() throws {
        for rate in [8000,12000,16000,24000,48000] {
            var decoder = try OpusDecoder(sampleRate: rate, channels: 2)
            let duration = rate / 5
            XCTAssertEqual(try decoder.recoverInt16(samples: duration).count, 2 * duration)
            XCTAssertEqual(decoder.lastPacketDuration, duration)
        }
    }

    func testAllThreeCodedModesAndTransitionRanges() throws {
        let records = try corpus("forced-modes")
        XCTAssertEqual(records.count, 48)
        var decoder = try OpusDecoder(sampleRate: 48000, channels: 2)
        for (i, record) in records.enumerated() {
            let expected: OpusMode = i < 12 || i >= 36 ? .silk : (i < 25 ? .hybrid : .celt)
            XCTAssertEqual(try OpusPacket(record.bytes).header.mode, expected, "frame \(i)")
            XCTAssertEqual(try decoder.decodeInt16(record.bytes).count, 1920)
            XCTAssertEqual(decoder.finalRange, record.range, "frame \(i)")
        }
    }

    func testModeTransitionsAgainstReference() throws {
        let records = try corpus()
        #if FixedPoint
        let expected = try fixture("reference-fixed", "pcm")
        #else
        let expected = try fixture("reference", "pcm")
        #endif
        var decoder = try OpusDecoder(sampleRate: 48000,channels: 2)
        for _ in 0..<2 {
            var cursor = 0
            for (index, record) in records.enumerated() {
                let pcm = try decoder.decodeInt16(record.bytes)
                XCTAssertEqual(pcm.count,1920)
                XCTAssertEqual(decoder.finalRange,record.range,"Frame \(index)")
                for i in stride(from: 0,to: pcm.count,by: 96) {
                    for channel in 0..<2 {
                        let sample = Int16(bitPattern: UInt16(expected[cursor]) | UInt16(expected[cursor+1]) << 8)
                        XCTAssertLessThanOrEqual(abs(Int(pcm[i+channel])-Int(sample)),2,"Frame \(index)")
                        cursor += 2
                    }
                }
            }
            XCTAssertEqual(cursor,expected.count)
            decoder.reset()
        }
    }

    func testInBandFECRecoversDroppedFrame() throws {
        let records = try corpus("fec"), expected = try fixture("fec", "pcm")
        XCTAssertEqual(records.count, 3)
        XCTAssertTrue(try OpusPacket(records[2].bytes).hasInBandFEC)
        var decoder = try OpusDecoder(sampleRate: 16000, channels: 1)
        _ = try decoder.decodeInt16(records[0].bytes)
        var concealed = decoder
        let recovered = try decoder.recoverInt16(samples: 320, from: records[2].bytes)
        XCTAssertNotEqual(recovered, try concealed.recoverInt16(samples: 320))
        XCTAssertEqual(recovered.count*2, expected.count)
        for (i, sample) in recovered.enumerated() {
            let bits = UInt16(expected[2*i]) | UInt16(expected[2*i+1]) << 8
            XCTAssertLessThanOrEqual(abs(Int(sample)-Int(Int16(bitPattern: bits))), 1)
        }
        _ = try decoder.decodeInt16(records[2].bytes)
        XCTAssertEqual(decoder.finalRange, records[2].range)
    }

    func testIndependentConcurrentCodecs() async throws {
        let samples = (0..<320).map { Int16($0*107 % 13000 - 6500) }
        try await withThrowingTaskGroup(of: ([UInt8],[Int16]).self) { group in
            for _ in 0..<8 {
                group.addTask {
                    var encoder = try OpusEncoder(sampleRate: 16000, channels: 1, bitrate: 32000)
                    var decoder = try OpusDecoder(sampleRate: 16000, channels: 1)
                    var bytes = [UInt8](), pcm = [Int16]()
                    for _ in 0..<6 {
                        let packet = try encoder.encode(samples)
                        bytes += packet
                        pcm += try decoder.decodeInt16(packet)
                    }
                    return (bytes,pcm)
                }
            }
            let first = try await group.next()!
            for try await result in group {
                XCTAssertEqual(first.0,result.0)
                XCTAssertEqual(first.1,result.1)
            }
        }
    }

    func testSlicesAndIndependentState() throws {
        let records = try corpus()
        var decoder = try OpusDecoder(sampleRate: 48000,channels: 2)
        _ = try decoder.decodeFloat(records[0].bytes)
        var copy = decoder, storage = [Float](repeating: -9,count: 1924)
        try storage.withUnsafeMutableBufferPointer {
            XCTAssertThrowsError(try decoder.decode(records[1].bytes,into: .init(rebasing: $0[1..<1920])))
            XCTAssertEqual(try decoder.decode(records[1].bytes,into: .init(rebasing: $0[2..<1922])),960)
        }
        decoder.reset()
        XCTAssertEqual(Array(storage[2..<1922]),try copy.decodeFloat(records[1].bytes))
        XCTAssertEqual([storage[0],storage[1],storage[1922],storage[1923]],[-9,-9,-9,-9])
    }

    func testMultistreamChannelMappingAndProjection() throws {
        let records = try corpus()
        var stereo = try OpusDecoder(sampleRate: 48000,channels: 2)
        var mono = try OpusDecoder(sampleRate: 48000,channels: 1)
        var multi = try MultistreamDecoder(sampleRate: 48000,streams: 2,coupledStreams: 1,mapping: [2,1,255,0,2])
        var projection = try ProjectionDecoder(sampleRate: 48000,channels: 2,streams: 1,coupledStreams: 1,
                                               demixingMatrix: [0,0,0,64,0,64,0,0])
        for record in records {
            let a = try stereo.decodeFloat(record.bytes), b = try mono.decodeFloat(record.bytes)
            var rp = Repacketizer()
            try rp.append(record.bytes)
            let packet = try rp.packet(selfDelimited: true) + record.bytes
            let result = try multi.decodeFloat(packet)
            let projected = try projection.decodeFloat(record.bytes)
            for i in 0..<960 {
                if Array(result[5*i..<5*i+5]) != [b[i],a[2*i+1],0,a[2*i],b[i]] ||
                    projected[2*i] != a[2*i+1]*0.5 || projected[2*i+1] != a[2*i]*0.5 {
                    XCTFail("Channel routing at sample \(i)"); return
                }
            }
        }
    }
}
