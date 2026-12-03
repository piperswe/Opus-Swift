// Packet-layout cases in tests/test_opus_api.c, test_parse(). See LICENSE.
import Foundation
import XCTest
@_spi(CCompatibility) import Opus

final class UpstreamPacketParseTests: XCTestCase {
    private let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"

    private struct Mismatch: Error {
        let toc: UInt8
        let packetBytes: Int
        let expectedFrames: Int
    }

    /// Compare layout and error code without copying or reading the frame payloads.
    private func check(_ packet: [UInt8], _ length: Int, count: Int = 0, size: Int = 0, last: Int? = nil,
                       offset: Int = 0, padding: Int = 0) throws {
        let mismatch = Mismatch(toc: packet[0], packetBytes: length, expectedFrames: count)
        do {
            let layout = try OpusPacketLayout(packet.prefix(length))
            guard count > 0, layout.frames.count == count, layout.header.toc == packet[0],
                  layout.payloadOffset == offset, layout.padding.count == padding,
                  layout.byteCount == length else { throw mismatch }
            var position = offset
            for (i, range) in layout.frames.enumerated() {
                let bytes = i == count-1 ? last ?? size : size
                guard range.lowerBound == position, range.count == bytes else { throw mismatch }
                position += bytes
            }
            guard position+padding == length else { throw mismatch }
        } catch OpusError.invalidPacket {
            if count != 0 { throw mismatch }
        }
    }

    private func setLength(_ value: Int, in packet: inout [UInt8], at index: Int) -> Int {
        if value < 252 { packet[index] = UInt8(value); return 1 }
        packet[index] = UInt8(252+(value & 3))
        packet[index+1] = UInt8(truncatingIfNeeded: (value-252) >> 2)
        return 2
    }

    func testOneAndTwoFrameHeaders() throws {
        var packet = [UInt8](repeating: 0, count: 2560)
        for config in 0..<64 {
            packet[0] = UInt8(config << 2)
            try check(packet, 4, count: 1, size: 3, offset: 1)
            packet[0] |= 1
            for length in stride(from: 0, through: 2553, by: full ? 1 : 11) {
                let valid = length%2 == 1 && length <= 2551
                try check(packet, length, count: valid ? 2 : 0, size: max(0,(length-1)/2), offset: 1)
            }
            packet[0] = UInt8(config << 2 | 2)
            try check(packet, 1)
            packet[1] = 252
            try check(packet, 2)
            for bytes in stride(from: 0, to: 1275, by: full ? 1 : 7) {
                let start = 1 + setLength(bytes, in: &packet, at: 1)
                try check(packet, start+bytes-1)
                try check(packet, start+bytes+1276)
                try check(packet, start+bytes, count: 2, size: bytes, last: 0, offset: start)
                try check(packet, 2*bytes+4, count: 2, size: bytes, last: bytes+4-start, offset: start)
            }
        }
    }

    func testMultipleConstantSizeFrames() throws {
        var packet = [UInt8](repeating: 0, count: 63752)
        for config in 0..<64 {
            packet[0] = UInt8(config << 2 | 3)
            let duration = PacketHeader(toc: packet[0]).samplesPerFrame(at: 48000)
            for count in 49...64 {
                for flag in [0,64,128,192] {
                    packet[1] = UInt8((count & 63)+flag)
                    try check(packet, 1275)
                }
            }
            for flag in [0,128] {
                packet[1] = UInt8(flag+1)
                for size in stride(from: 0, through: 1275, by: full ? 1 : 13) {
                    try check(packet, size+2, count: 1, size: size, offset: 2)
                }
                try check(packet, 1278)
            }
            for count in 2...48 {
                packet[1] = UInt8(count)
                for length in stride(from: 2, to: (count+2)*1275, by: full ? 1 : 127) {
                    let size = (length-2)/count
                    let valid = duration*count <= 5760 && (length-2)%count == 0 && size <= 1275
                    try check(packet, length, count: valid ? count : 0, size: size, offset: 2)
                }
            }
            let maximum = 5760/duration
            packet[1] = UInt8(maximum)
            try check(packet, 1275*maximum+2, count: maximum, size: 1275, offset: 2)
        }
    }

    func testMultipleVariableSizeFrames() throws {
        var packet = [UInt8](repeating: 0, count: 61400)
        for config in 0..<64 {
            packet[0] = UInt8(config << 2 | 3)
            let duration = PacketHeader(toc: packet[0]).samplesPerFrame(at: 48000)
            for count in 2...48 {
                let fits = duration*count <= 5760
                packet[1] = UInt8(128+count)
                try check(packet, count)
                packet[2] = 252
                for i in 3..<(count+2) { packet[i] = 0 }
                try check(packet, count+2)
                packet[2] = 0
                try check(packet, count)
                packet[2] = 252
                try check(packet, count+253)
                packet[2] = 0
                try check(packet, count+1, count: fits ? count : 0, offset: count+1)
                for base in [50,201,403,700,1472,5110,20400,61298] {
                    let length = base+config, first = (length-count-2)/count
                    var pos = 2
                    for _ in 1..<count { pos += setLength(first, in: &packet, at: pos) }
                    let last = length-pos-first*(count-1)
                    let valid = fits && first <= 1275 && (0...1275).contains(last)
                    try check(packet, length, count: valid ? count : 0, size: first, last: last, offset: pos)
                }
            }
        }
    }

    func testMultiplePaddingLengthBytes() throws {
        var packet = [UInt8](repeating: 0, count: 67000)
        for config in 0..<64 {
            packet[0] = UInt8(config << 2 | 3)
            packet[1] = 193
            for i in 2..<127 { packet[i] = 255 }
            try check(packet, 127)
            for (index, base) in [0,72,512,1275].enumerated() {
                for padding in stride(from: index, to: 65025, by: full ? 11 : 997) {
                    let n = padding/254
                    for i in 0..<n { packet[2+i] = 255 }
                    packet[2+n] = UInt8(padding%254)
                    let offset = n+3, size = base+config
                    if index == 0 && config == 63 { try check(packet, offset+padding-1) }
                    try check(packet, offset+padding+size, count: size <= 1275 ? 1 : 0, size: size, offset: offset, padding: padding)
                }
            }
        }
    }
}
