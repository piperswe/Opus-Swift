// Adapted from celt/tests/test_unit_entropy.c and test_unit_laplace.c. See LICENSE.
import XCTest
@testable import Opus

final class RangeCoderTests: XCTestCase {
    func testUniformIntegersAndRawBits() {
        var enc = RangeEncoder(capacity: 1_000_000)
        for total: UInt32 in 2..<1024 {
            for symbol in 0..<total { enc.encodeUInt(symbol, total: total) }
        }
        for count in 1..<16 {
            for symbol: UInt32 in 0..<(1 << count) {
                let start = enc.tell
                enc.encodeBits(symbol, count: count)
                if enc.tell - start != count { XCTFail("Raw bit length"); return }
            }
        }
        enc.finish()
        XCTAssertFalse(enc.failed)
        var dec = RangeDecoder(enc.buffer[...])
        for total: UInt32 in 2..<1024 {
            for symbol in 0..<total where dec.decodeUInt(total: total) != symbol {
                XCTFail("Uniform symbol \(symbol) of \(total)"); return
            }
        }
        for count in 1..<16 {
            for symbol: UInt32 in 0..<(1 << count) where dec.decodeBits(count: count) != symbol {
                XCTFail("Raw symbol \(symbol) of width \(count)"); return
            }
        }
        XCTAssertEqual(dec.tellFractional, enc.tellFractional)
        XCTAssertEqual(dec.range, enc.range)
    }

    func testRangeDataWinsWhenBufferFills() {
        var enc = RangeEncoder(capacity: 2)
        enc.encodeBits(0x55, count: 7)
        let values: [UInt32] = [1,1,1,1,2,6]
        for (i, value) in values.enumerated() { enc.encodeUInt(value, total: UInt32(i+2)) }
        enc.finish()
        XCTAssertTrue(enc.failed)
        var dec = RangeDecoder(enc.buffer[...])
        XCTAssertEqual(dec.decodeBits(count: 7), 5)
        for (i, value) in values.enumerated() { XCTAssertEqual(dec.decodeUInt(total: UInt32(i+2)), value) }
    }

    func testPatchingAndOverfill() {
        var enc = RangeEncoder(capacity: 32)
        for logp in [1,1,1,1,2] { enc.encodeBit(false, logProbability: logp) }
        enc.patchInitialBits(3, count: 2)
        XCTAssertFalse(enc.failed)
        enc.patchInitialBits(0, count: 5)
        XCTAssertTrue(enc.failed)
        enc.finish()
        XCTAssertEqual(enc.offset, 1)
        XCTAssertEqual(enc.buffer[0], 192)

        enc = RangeEncoder(capacity: 32)
        for (bit, logp) in [(false,1),(false,1),(true,6),(false,2)] { enc.encodeBit(bit, logProbability: logp) }
        enc.patchInitialBits(0, count: 2)
        enc.finish()
        XCTAssertFalse(enc.failed)
        XCTAssertEqual(enc.offset, 2)
        XCTAssertEqual(enc.buffer[0], 63)

        for count in [48,17] {
            enc = RangeEncoder(capacity: 2)
            if count == 48 { enc.encodeBit(false, logProbability: 2) }
            for _ in 0..<count { enc.encodeBits(0, count: 1) }
            enc.finish()
            XCTAssertTrue(enc.failed)
        }
    }

    func testLaplace() {
        var rng = SeededRandom()
        var cases = [(3,6000), (0,5800), (-1,5600)]
        for _ in 3..<10_000 { cases.append((Int(rng.next()%15)-7, Int(rng.next()%11000)+5000)) }
        func zero(_ decay: Int) -> Int { 32735 * (16384 - decay) / (16384 + decay) + 1 }
        var enc = RangeEncoder(capacity: 40000)
        for i in cases.indices {
            let decay = cases[i].1
            enc.encodeLaplace(&cases[i].0, zeroFrequency: zero(decay), decay: decay)
        }
        enc.finish()
        XCTAssertFalse(enc.failed)
        var dec = RangeDecoder(enc.buffer.prefix(enc.offset))
        for (value, decay) in cases {
            XCTAssertEqual(dec.decodeLaplace(zeroFrequency: zero(decay), decay: decay), value)
        }
        XCTAssertEqual(dec.range, enc.range)
    }
}

extension RangeCoderTests {
    func testSeededStreamsAndTellAtEachSymbol() {
        let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"
        var random = SeededRandom()
        for iteration in 0..<(full ? 409600 : 512) {
            let total = random.next() % (1 << (random.next()%11)) + 10
            let size = Int(random.next() % (1 << (random.next()%9)))
            let zeros = random.next()%13 == 0
            var encoder = RangeEncoder(capacity: 10000), positions = [encoder.tellFractional]
            var symbols = [UInt32]()
            for _ in 0..<size {
                let symbol = zeros ? 0 : random.next()%total
                encoder.encodeUInt(symbol,total: total)
                symbols.append(symbol); positions.append(encoder.tellFractional)
            }
            if random.next().isMultiple(of: 2) {
                while !encoder.tell.isMultiple(of: 8) { encoder.encodeUInt(random.next()%2,total: 2) }
            }
            let bits = encoder.tell
            encoder.finish()
            if bits != encoder.tell || (bits+7)/8 < encoder.offset || encoder.failed { XCTFail("Stream \(iteration)"); return }
            var decoder = RangeDecoder(encoder.buffer[...])
            for i in symbols.indices {
                if decoder.tellFractional != positions[i] || decoder.decodeUInt(total: total) != symbols[i] ||
                    decoder.tellFractional != positions[i+1] { XCTFail("Stream \(iteration), symbol \(i)"); return }
            }
        }
    }

    func testMixedBinaryCodingMethods() {
        let full = ProcessInfo.processInfo.environment["OPUS_FULL_TESTS"] == "1"
        var random = SeededRandom()
        for iteration in 0..<(full ? 409600 : 512) {
            var encoder = RangeEncoder(capacity: 10000), symbols = [(Bool,Int,Int)]()
            let count = Int(random.next() % (1 << (random.next()%9)))
            for _ in 0..<count {
                let bit = random.next() >> 31 != 0, logp = Int(random.next()%15)+1
                let total = UInt32(1) << logp
                switch random.next() >> 30 {
                case 0,1: encoder.encode(bit ? total-1 : 0,bit ? total : total-1,total: total)
                case 2: encoder.encodeBit(bit,logProbability: logp)
                default: encoder.encodeSymbol(bit ? 1 : 0,icdf: [1,0],bits: logp)
                }
                symbols.append((bit,logp,encoder.tellFractional))
            }
            encoder.finish()
            var decoder = RangeDecoder(encoder.buffer[...])
            for (bit,logp,position) in symbols {
                let value: Bool
                switch random.next() >> 30 {
                case 0,1:
                    let total = UInt32(1) << logp
                    value = decoder.decode(total: total) >= total-1
                    decoder.update(value ? total-1 : 0,value ? total : total-1,total: total)
                case 2: value = decoder.decodeBit(logProbability: logp)
                default: value = decoder.decodeSymbol(icdf: [1,0],bits: logp) != 0
                }
                if value != bit || decoder.tellFractional != position {
                    XCTFail("Mixed stream \(iteration), logp \(logp)"); return
                }
            }
        }
    }
}
