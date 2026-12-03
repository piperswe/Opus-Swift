import Foundation
import XCTest
@testable import Opus

final class PacketsTests: XCTestCase {
    func testAllConfigurationsAndFramingCodes() throws {
        for configuration in 0..<64 {
            let base = UInt8(configuration << 2)
            let expected = PacketHeader(toc: base)
            for (code, bytes, lengths) in [(0, [7], [1]), (1, [7,8], [1,1]),
                                           (2, [0,7], [0,1]), (3, [130,0,7], [0,1])] {
                let sliced = [0xfe, base | UInt8(code)] + bytes.map(UInt8.init)
                let packet = try OpusPacket(sliced.dropFirst())
                XCTAssertEqual(packet.frames.map(\.count), lengths)
                XCTAssertEqual(packet.header.channels, expected.channels)
                XCTAssertEqual(packet.header.samplesPerFrame(at: 8000) * 6,
                               packet.header.samplesPerFrame(at: 48000))
            }
        }
    }

    func testPaddingBoundariesAndSubstreamLengths() throws {
        let input: [UInt8] = [0x80, 7, 8]
        for count in [3,4,5,257,258,259,260,513,514,1275] {
            let padded = try OpusPacket.pad(input, to: count)
            XCTAssertEqual(padded.count, count)
            XCTAssertEqual(try OpusPacket.unpad(padded), input)
        }
        let multi: [UInt8] = [0x80, 2, 0x10, 0xff, 0x80, 0xee]
        let padded = try OpusPacket.pad(multi, to: 280, streams: 2)
        XCTAssertEqual(padded.prefix(4), multi.prefix(4))
        XCTAssertEqual(try OpusPacket.unpad(padded, streams: 2), multi)
        for size in [0,1,251,252,253,254,255,256,1274,1275] {
            let bytes: [UInt8] = [0x80] + Array(repeating: 0xab, count: size)
            var rp = Repacketizer()
            try rp.append(bytes)
            let delimited = try rp.packet(selfDelimited: true)
            let parsed = try OpusPacket((delimited + [0xff])[...], selfDelimited: true)
            XCTAssertEqual(parsed.byteCount, delimited.count)
            XCTAssertEqual(parsed.frames[0], bytes.dropFirst())
        }
    }

    func testMaximumDurationAndAtomicAppend() throws {
        var rp = Repacketizer()
        for _ in 0..<48 { try rp.append([0x80, 1]) }
        XCTAssertThrowsError(try rp.append([0x80, 2]))
        XCTAssertThrowsError(try rp.append([0x40, 3]))
        XCTAssertEqual(rp.frameCount, 48)
        XCTAssertEqual(try OpusPacket(rp.packet()).frames.count, 48)
        XCTAssertEqual(try rp.packet(frames: 47..<48), [0x80,1])
        rp.reset()
        XCTAssertThrowsError(try rp.packet())
    }

    func testExtensions() throws {
        func item(_ id: Int, _ frame: Int, _ text: String) -> PacketExtension {
            PacketExtension(id: id, frame: frame, data: Array(text.utf8)[...])
        }
        let entries = [item(2,0,"a"), item(32,10,"DRED"), item(33,1,"NOT DRED"), item(3,4,"")]
        let expected: [UInt8] = [5,97,2,67,8] + Array("NOT DRED".utf8) + [3,3,6,3,6,64] + Array("DRED".utf8)
        XCTAssertEqual(try PacketExtension.encode(entries), expected)
        XCTAssertEqual(try PacketExtension.encode(entries, paddedTo: 27), [1,1,1,1] + expected)
        let padded = try PacketExtension.encode(entries, paddedTo: 32)
        XCTAssertEqual(padded.count, 32)
        XCTAssertEqual(try PacketExtension.count(in: padded[...]), 4)
        XCTAssertEqual(try PacketExtension.parse(padded[...], capacity: 10), entries.sorted { $0.frame < $1.frame })
        XCTAssertEqual(try PacketExtension.encode([], paddedTo: 0), [])
        XCTAssertThrowsError(try PacketExtension.encode(entries, paddedTo: 4)) {
            XCTAssertEqual($0 as? OpusError, .bufferTooSmall)
        }
        let single = try PacketExtension.encode([item(32,1,"DRED")], paddedTo: 32)
        XCTAssertThrowsError(try PacketExtension.parse(single[...], capacity: 0)) {
            XCTAssertEqual($0 as? OpusError, .bufferTooSmall)
        }
        for bad in [item(256,0,"a"),item(1,0,"a"),item(33,48,"a"),item(2,0,"abcd")] {
            XCTAssertThrowsError(try PacketExtension.encode([bad])) {
                XCTAssertEqual($0 as? OpusError, .badArgument)
            }
        }
        var bad = expected
        bad[4] = 255
        XCTAssertThrowsError(try PacketExtension.count(in: bad[...]))
        XCTAssertThrowsError(try PacketExtension.parse(bad[...]))
        bad = expected
        bad[14] = 255
        XCTAssertEqual(try PacketExtension.count(in: bad[...]),4)
        XCTAssertThrowsError(try PacketExtension.parse(bad[...]))
    }

    func testRandomExtensionsParse() throws {
        var rng = UpstreamRandom()
        _ = rng.next() // Printed by test_opus_extensions before its first random packet.
        let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"
        var payload = [UInt8](repeating: 0, count: 200)
        for _ in 0..<(full ? 100_000_000 : 2000) {
            let length = Int(rng.next()%201)
            for i in 0..<length { payload[i] = UInt8(truncatingIfNeeded: rng.next()) }
            let capacity = Int(rng.next()%101)
            var count = 0
            do {
                try PacketExtension.visit(payload.prefix(length)) { item in
                    guard count < capacity else { throw OpusError.bufferTooSmall }
                    guard (0..<48).contains(item.frame), (2...127).contains(item.id),
                          item.data.startIndex >= 0, item.data.endIndex <= length else {
                        XCTFail("Extension outside packet or frame range")
                        return false
                    }
                    count += 1
                    return true
                }
            } catch OpusError.invalidPacket { continue }
              catch OpusError.bufferTooSmall { continue }
        }
    }

    func testExtensionOutputRange() throws {
        let entries = [PacketExtension(id: 33,frame: 0,data: Array("abcdefg".utf8)[...]),
                       PacketExtension(id: 100,frame: 0,data: Array("uvwxyz".utf8)[...])]
        let encoded = try PacketExtension.encode(entries)
        let frame: [UInt8] = [123,65,UInt8(encoded.count),0]+encoded
        var rp = Repacketizer()
        try rp.append(frame)
        try rp.append([123,1,UInt8(encoded.count),0])
        try rp.append(frame)
        let packet = try OpusPacket(rp.packet())
        XCTAssertEqual(try PacketExtension.count(in: packet.padding),4)
        let parsed = try PacketExtension.parse(packet.padding)
        XCTAssertEqual(parsed.map(\.frame),[0,0,2,2])
        XCTAssertEqual(parsed.map(\.id),[33,100,33,100])
        XCTAssertEqual(parsed.map(\.data), (entries+entries).map(\.data))
    }

    func testExtensionsAcrossMergedPackets() throws {
        let packet: [UInt8] = [0x83,65,2,11,64,42]
        var rp = Repacketizer()
        try rp.append(packet)
        try rp.append([0x80,12])
        try rp.append(packet)
        let merged = try OpusPacket(rp.packet(paddedTo: 350))
        XCTAssertEqual(merged.frames.map(Array.init), [[11],[12],[11]])
        let extensions = try PacketExtension.parse(merged.padding)
        XCTAssertEqual(extensions.map(\.frame), [0,2])
        XCTAssertEqual(extensions.map(\.id), [32,32])
        XCTAssertEqual(try OpusPacket.unpad(rp.packet()), [0x83,3,11,12,11])
    }
}
