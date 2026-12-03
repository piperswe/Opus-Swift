import Foundation
import XCTest
@testable import Opus

final class EncoderModeTests: XCTestCase {
    func testModeBandwidthAndChannelDecisions() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "encoder-modes", withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let bitrates = [6000,9000,12000,16000,18000,20000,24000,32000,48000,64000,96000]
        var seed: UInt32 = 42
        let pcm = (0..<1920).map { _ -> Int16 in
            seed = seed &* 1664525 &+ 1013904223
            return Int16(truncatingIfNeeded: seed >> 16)
        }
        XCTAssertEqual(rows.count, 60)
        for row in rows {
            let fields = row.split(separator: " ")
            let rate = try XCTUnwrap(Int(fields[0])), channels = try XCTUnwrap(Int(fields[1]))
            let application = try XCTUnwrap(Int32(fields[2]).flatMap(OpusApplication.init(rawValue:)))
            let signal = try XCTUnwrap(Int32(fields[3]).flatMap(OpusSignal.init(rawValue:)))
            let frame = Array(pcm.prefix(rate/50*channels))
            XCTAssertEqual(fields.count, 4+bitrates.count)
            for (target, field) in zip(bitrates, fields.dropFirst(4)) {
                var encoder = try OpusEncoder(sampleRate: rate, channels: channels, bitrate: target, application: application)
                try encoder.setComplexity(5)
                encoder.signal = signal
                let packet = try encoder.encode(frame)
                XCTAssertEqual(packet[0] & 0xfc, UInt8(field, radix: 16), "\(rate)/\(channels)/\(application)/\(signal)/\(target)")
            }
        }
    }
}
