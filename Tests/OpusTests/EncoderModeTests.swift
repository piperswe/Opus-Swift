import Foundation
import XCTest
@testable import Opus

final class EncoderModeTests: XCTestCase {
    func testCELTInputFadesAgainstReference() throws {
        #if FixedPoint
        let fixture = "fixed-input-fade"
        #else
        let fixture = "input-fade"
        #endif
        let url = try XCTUnwrap(Bundle.module.url(forResource: fixture, withExtension: "txt", subdirectory: "Fixtures"))
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 80)
        var fade = CELTInputFade()
        var seed: UInt32 = 42
        for (index, row) in rows.enumerated() {
            let fields = row.split(separator: " ")
            XCTAssertEqual(fields.count, 6)
            if index % 8 == 0 {
                seed = 42
                fade = CELTInputFade()
            }
            let rate = try XCTUnwrap(Int(fields[0])), channels = try XCTUnwrap(Int(fields[1]))
            let frames = try XCTUnwrap(Int(fields[2])), highBand = try XCTUnwrap(Int(fields[3]))
            let width = try XCTUnwrap(Int(fields[4]))
            let samples = (0..<frames*channels).map { _ -> Float in
                seed = seed &* 1664525 &+ 1013904223
                return Float(Int16(truncatingIfNeeded: seed >> 16))/32768
            }
            let output = fade.apply(samples, channels: channels, sampleRate: rate,
                                    highBandRate: highBand < 0 ? nil : highBand, width: width)
            let hash = output.reduce(UInt32(2166136261)) { ($0 ^ $1.bitPattern) &* 16777619 }
            XCTAssertEqual(hash, UInt32(fields[5], radix: 16), "frame \(index) at \(rate) Hz")
        }
    }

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
