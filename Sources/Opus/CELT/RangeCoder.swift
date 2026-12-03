// Port of celt/entcode.c, entenc.c and entdec.c.
// Copyright 2001–2011 Timothy B. Terriberry, 2008–2009 Xiph.Org Foundation. See LICENSE.

private let top: UInt32 = 1 << 31
private let bottom: UInt32 = 1 << 23
private let corrections: [UInt32] = [35733, 38967, 42495, 46340, 50535, 55109, 60097, 65535]

protocol RangeCoder {
    var range: UInt32 { get }
    var totalBits: Int { get }
}

extension RangeCoder {
    var tell: Int { totalBits - (32 - range.leadingZeroBitCount) }
    var tellFractional: Int {
        let log = 32 - range.leadingZeroBitCount
        let normalized = range >> (log - 16)
        let band = Int(normalized >> 12) - 8
        return 8 * (totalBits - log) - band - (normalized > corrections[band] ? 1 : 0)
    }
}

/// The interval coder writes at the front of the packet. Uncoded low bits are
/// placed at the back and may share the last partially used arithmetic byte.
struct RangeEncoder: RangeCoder {
    private(set) var range = top
    private(set) var totalBits = 33
    private(set) var buffer: [UInt8]
    private(set) var failed = false
    private(set) var offset = 0
    private var value: UInt32 = 0
    private var pending: Int = -1
    private var carryBytes = 0
    private var tailOffset = 0
    private var window: UInt32 = 0
    private var windowBits = 0

    init(capacity: Int) { buffer = Array(repeating: 0, count: capacity) }

    mutating func accountForSilentFrame() {
        totalBits += buffer.count * 8 - tell
    }

    private mutating func write(_ byte: UInt8, tail: Bool = false) {
        guard offset + tailOffset < buffer.count else { failed = true; return }
        if tail {
            tailOffset += 1
            buffer[buffer.count - tailOffset] = byte
        } else {
            buffer[offset] = byte
            offset += 1
        }
    }

    private mutating func carryOut(_ symbol: UInt32) {
        if symbol == 255 { carryBytes += 1; return }
        let carry = Int(symbol >> 8)
        if pending >= 0 { write(UInt8(truncatingIfNeeded: pending + carry)) }
        for _ in 0..<carryBytes { write(UInt8(truncatingIfNeeded: 255 + carry)) }
        carryBytes = 0
        pending = Int(symbol & 255)
    }

    private mutating func normalize() {
        while range <= bottom {
            carryOut(value >> 23)
            value = value << 8 & (top - 1)
            range <<= 8
            totalBits += 8
        }
    }

    mutating func encode(_ low: UInt32, _ high: UInt32, total: UInt32) {
        let step = range / total
        if low > 0 {
            value &+= range - step * (total - low)
            range = step * (high - low)
        } else { range -= step * (total - high) }
        normalize()
    }

    mutating func encodeBit(_ bit: Bool, logProbability: Int) {
        let unit = range >> logProbability
        range -= unit
        if bit { value &+= range; range = unit }
        normalize()
    }

    mutating func encodeSymbol<T: FixedWidthInteger>(_ symbol: Int, icdf: [T], bits: Int = 8) {
        let total: UInt32 = 1 << bits
        let low = symbol == 0 ? 0 : total - UInt32(icdf[symbol - 1])
        encode(low, total - UInt32(icdf[symbol]), total: total)
    }

    mutating func encodeUInt(_ symbol: UInt32, total: UInt32) {
        let bits = max(0, 24 - (total - 1).leadingZeroBitCount)
        let high = symbol >> bits
        encode(high, high + 1, total: ((total - 1) >> bits) + 1)
        if bits > 0 { encodeBits(symbol & ((1 << bits) - 1), count: bits) }
    }

    mutating func encodeBits(_ bits: UInt32, count: Int) {
        if windowBits + count > 32 {
            while windowBits >= 8 {
                write(UInt8(truncatingIfNeeded: window), tail: true)
                window >>= 8
                windowBits -= 8
            }
        }
        window |= bits << windowBits
        windowBits += count
        totalBits += count
    }

    mutating func patchInitialBits(_ bits: UInt32, count: Int) {
        let shift = 8 - count
        let mask = ((UInt32(1) << count) - 1) << shift
        let replacement = bits << shift
        if offset > 0 { buffer[0] = (buffer[0] & ~UInt8(mask)) | UInt8(replacement) }
        else if pending >= 0 { pending = (pending & ~Int(mask)) | Int(replacement) }
        else if range <= top >> count { value = (value & ~(mask << 23)) | (replacement << 23) }
        else { failed = true }
    }

    mutating func shrink(to size: Int) {
        guard size >= offset + tailOffset, size <= buffer.count else { failed = true; return }
        buffer.removeSubrange(size - tailOffset..<buffer.count - tailOffset)
    }

    mutating func finish() {
        var bits = range.leadingZeroBitCount
        var mask = (top - 1) >> bits
        var end = (value &+ mask) & ~mask
        if end | mask >= value &+ range {
            bits += 1
            mask >>= 1
            end = (value &+ mask) & ~mask
        }
        while bits > 0 {
            carryOut(end >> 23)
            end = (end << 8) & (top - 1)
            bits -= 8
        }
        if pending >= 0 || carryBytes > 0 { carryOut(0) }
        while windowBits >= 8 {
            write(UInt8(truncatingIfNeeded: window), tail: true)
            window >>= 8
            windowBits -= 8
        }
        if !failed && windowBits > 0 {
            guard tailOffset < buffer.count else { failed = true; return }
            if offset + tailOffset >= buffer.count && -bits < windowBits {
                window &= (1 << -bits) - 1
                failed = true
            }
            buffer[buffer.count - tailOffset - 1] |= UInt8(window)
        }
    }
}

struct RangeDecoder: RangeCoder {
    private var bytes: ArraySlice<UInt8>
    private var cursor: Int
    private var tail: Int
    private var previous: UInt32 = 0
    private var window: UInt32 = 0
    private var windowBits = 0
    private var value: UInt32 = 0
    private var step: UInt32 = 0
    private(set) var range: UInt32 = 128
    private(set) var totalBits = 9
    private(set) var failed = false

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        cursor = bytes.startIndex
        tail = bytes.endIndex
        previous = readByte()
        value = 127 - (previous >> 1)
        normalize()
    }

    private mutating func readByte() -> UInt32 {
        guard cursor < bytes.endIndex else { return 0 }
        defer { cursor += 1 }
        return UInt32(bytes[cursor])
    }

    private mutating func normalize() {
        while range <= bottom {
            range <<= 8
            totalBits += 8
            let last = previous
            previous = readByte()
            let symbol = (last << 8 | previous) >> 1
            value = ((value << 8) + (255 & ~symbol)) & (top - 1)
        }
    }

    mutating func decode(total: UInt32) -> UInt32 {
        step = range / total
        return total - min(value / step + 1, total)
    }
    mutating func update(_ low: UInt32, _ high: UInt32, total: UInt32) {
        let consumed = step * (total - high)
        value -= consumed
        range = low > 0 ? step * (high - low) : range - consumed
        normalize()
    }
    mutating func decodeBit(logProbability: Int) -> Bool {
        let unit = range >> logProbability
        let bit = value < unit
        if bit { range = unit }
        else { value -= unit; range -= unit }
        normalize()
        return bit
    }
    mutating func decodeSymbol<T: FixedWidthInteger>(icdf: [T], bits: Int = 8, offset: Int = 0) -> Int {
        let scale = range >> bits
        var upper = range
        for (symbol, entry) in icdf[offset...].enumerated() {
            let lower = scale * UInt32(entry)
            if value >= lower {
                value -= lower
                range = upper - lower
                normalize()
                return symbol
            }
            upper = lower
        }
        preconditionFailure("An inverse cumulative distribution must end in zero")
    }
    mutating func decodeUInt(total: UInt32) -> UInt32 {
        let bits = max(0, 24 - (total - 1).leadingZeroBitCount)
        let highTotal = ((total - 1) >> bits) + 1
        let high = decode(total: highTotal)
        update(high, high + 1, total: highTotal)
        let symbol = (high << bits) | (bits > 0 ? decodeBits(count: bits) : 0)
        if symbol >= total { failed = true; return total - 1 }
        return symbol
    }
    mutating func decodeBits(count: Int) -> UInt32 {
        while windowBits < count {
            if tail > bytes.startIndex {
                tail -= 1
                window |= UInt32(bytes[tail]) << windowBits
            }
            windowBits += 8
        }
        let bits = window & ((1 << count) - 1)
        window >>= count
        windowBits -= count
        totalBits += count
        return bits
    }
}

extension RangeDecoder {
    /// Silent CELT frames reserve the rest of the packet without reading more symbols.
    mutating func advanceBitAccounting(by count: Int) { totalBits += count }
}

extension RangeDecoder {
    mutating func removeRedundancy(_ length: Int) {
        bytes = bytes.dropLast(length)
        tail = bytes.endIndex
    }
}
