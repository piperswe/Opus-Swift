// Port of test_repacketizer_api() from tests/test_opus_api.c. See LICENSE.
import Foundation
import XCTest
import Opus

final class UpstreamRepacketizerTests: XCTestCase {
    private let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"

    func testRejectedInputAndPadding() throws {
        var repacketizer = Repacketizer()
        for packet: [UInt8] in [[],[1,0],[2],[3],[2,255],[2,250]+Array(repeating: 0,count: 249),
                               [3,0],[3,49]+Array(repeating: 0,count: 98)] {
            XCTAssertThrowsError(try repacketizer.append(packet)) { XCTAssertEqual($0 as? OpusError,.invalidPacket) }
        }
        XCTAssertEqual(repacketizer.frameCount,0)
        try repacketizer.append([0,0,0])
        XCTAssertThrowsError(try repacketizer.append([4,0,0])) { XCTAssertEqual($0 as? OpusError,.invalidPacket) }
        let invalid: [UInt8] = [79,112,0,0]
        XCTAssertEqual(try OpusPacket.pad(invalid,to: 4),invalid)
        XCTAssertThrowsError(try OpusPacket.pad(invalid,to: 5)) { XCTAssertEqual($0 as? OpusError,.invalidPacket) }
        XCTAssertThrowsError(try OpusPacket.unpad(invalid)) { XCTAssertEqual($0 as? OpusError,.invalidPacket) }
        XCTAssertThrowsError(try OpusPacket.pad([],to: 5)) { XCTAssertEqual($0 as? OpusError,.badArgument) }
        XCTAssertThrowsError(try OpusPacket.unpad([])) { XCTAssertEqual($0 as? OpusError,.badArgument) }
        XCTAssertThrowsError(try OpusPacket.pad([0,0,0,0,0],to: 4)) { XCTAssertEqual($0 as? OpusError,.badArgument) }
    }

    private func checkOutput(_ rp: Repacketizer, length: Int, code: UInt8) throws {
        let packet = try rp.packet(frames: 0..<rp.frameCount)
        XCTAssertEqual(packet.count,length)
        XCTAssertEqual(packet[0] & 3,code)
        if code == 3 { XCTAssertEqual(Int(packet[1] & 63),rp.frameCount) }
        var buffer = [UInt8](repeating: 0,count: length)
        try buffer.withUnsafeMutableBufferPointer { output in
            XCTAssertEqual(try rp.packet(into: output),length)
            for n in Set([0,min(1,length-1),length-1]) {
                XCTAssertThrowsError(try rp.packet(into: .init(rebasing: output.prefix(n)))) {
                    XCTAssertEqual($0 as? OpusError,.bufferTooSmall)
                }
            }
        }
        XCTAssertEqual(buffer,packet)
        XCTAssertEqual(try OpusPacket.unpad(packet),packet)
        let first = try OpusPacket.pad(packet,to: length+1)
        let second = try OpusPacket.pad(first,to: length+256,streams: 1)
        XCTAssertEqual(try OpusPacket.unpad(second,streams: 1),packet)
    }

    func testRepeatedConstantLengthFrames() throws {
        for j in 0..<32 {
            let toc = UInt8(((j*2)+(j & 1))*4)
            let maximum = 960/PacketHeader(toc: toc).samplesPerFrame(at: 8000)
            for n in 1...maximum {
                let code: UInt8 = n == 1 ? 0 : (n == 2 ? 1 : 3)
                let header: [UInt8] = n > 2 ? [toc|code,UInt8(n)] : [toc|code]
                let sizes = full ? Array(stride(from: 0,through: 1350,by: 3)) : [0,3,126,255,1275,1350]
                for bytes in sizes where bytes.isMultiple(of: n) {
                    let packet = header + Array(repeating: UInt8(0),count: bytes)
                    var rp = Repacketizer()
                    for count in 0...(maximum/n+1) {
                        let keep = bytes <= 1275*n && count <= maximum/n
                        if count > 0 {
                            if keep { try rp.append(packet) }
                            else { XCTAssertThrowsError(try rp.append(packet)) { XCTAssertEqual($0 as? OpusError,.invalidPacket) } }
                        }
                        let accepted = bytes > 1275*n ? 0 : min(count,maximum/n)
                        let frames = accepted*n
                        XCTAssertEqual(rp.frameCount,frames)
                        if frames == 0 { XCTAssertThrowsError(try rp.packet()); continue }
                        try checkOutput(rp,length: bytes*accepted+(frames > 2 ? 2 : 1),code: frames == 1 ? 0 : (frames == 2 ? 1 : 3))
                    }
                }
            }
        }
    }

    func testVariableAndMixedFrameLengths() throws {
        for j in 0..<32 {
            let toc = UInt8(((j*2)+(j & 1))*4)
            let maximum = 960/PacketHeader(toc: toc).samplesPerFrame(at: 8000)
            var rp = Repacketizer(), payload = 0
            for n in 1...(maximum+2) {
                let packet = [toc]+Array(repeating: UInt8(0),count: n-1)
                if n <= maximum { try rp.append(packet); payload += n-1 }
                else { XCTAssertThrowsError(try rp.append(packet)) }
                let frames = min(n,maximum)
                let header = frames == 1 ? 1 : (frames == 2 ? 2 : frames+1)
                try checkOutput(rp,length: payload+header,code: frames == 1 ? 0 : (frames == 2 ? 2 : 3))
            }
        }
        for (first,second,length,control): ([UInt8],[UInt8],Int,UInt8) in [
            ([0,1,2,3,4],[1,1,2,3,4,5,6,7,8],14,3), ([1,1,2,3,4,5,6,7,8],[0,1,2],14,131),
            ([2,4,1,2,3,4,5,6],[2,4,1,2,3,4,5,6],17,132),
            ([2,4,1,2,3,4,5,6,7,8],[2,4,1,2,3,4,5,6,7,8],18,4)
        ] {
            var rp = Repacketizer()
            try rp.append(first); try rp.append(second)
            let packet = try rp.packet()
            XCTAssertEqual(packet.count,length)
            XCTAssertEqual(packet[1],control)
            for i in 0..<rp.frameCount {
                let isolated = try rp.packet(frames: i..<i+1)
                XCTAssertEqual(isolated[0] & 3,0)
            }
        }
    }
}
