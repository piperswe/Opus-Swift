// Derived from libopus 1.5.2, src/opus.c and src/opus_decoder.c.
// Copyright Xiph.Org Foundation and contributors. See LICENSE.

public enum OpusError: Int32, Error, Sendable, CustomStringConvertible {
    case badArgument = -1, bufferTooSmall = -2, internalError = -3
    case invalidPacket = -4, unimplemented = -5, invalidState = -6, allocationFailure = -7

    @_spi(CCompatibility) public var staticMessage: StaticString {
        switch self {
        case .badArgument: "invalid argument"
        case .bufferTooSmall: "buffer too small"
        case .internalError: "internal error"
        case .invalidPacket: "corrupted stream"
        case .unimplemented: "request not implemented"
        case .invalidState: "invalid state"
        case .allocationFailure: "memory allocation failed"
        }
    }

    public var description: String { staticMessage.description }
}

public enum OpusMode: Sendable { case silk, hybrid, celt }
public enum OpusBandwidth: Int32, Sendable {
    case narrow = 1101, medium, wide, superwide, full
}

public struct PacketHeader: Equatable, Sendable {
    public let toc: UInt8
    public init(toc: UInt8) { self.toc = toc }

    public var channels: Int { toc & 4 == 0 ? 1 : 2 }
    public var mode: OpusMode {
        if toc >= 128 { return .celt }
        return toc >= 96 ? .hybrid : .silk
    }
    public var bandwidth: OpusBandwidth {
        switch toc >> 3 {
        case 0...3, 16...19: .narrow
        case 4...7: .medium
        case 8...11, 20...23: .wide
        case 12...13, 24...27: .superwide
        default: .full
        }
    }
    public func samplesPerFrame(at rate: Int32) -> Int {
        let scale = Int((toc >> 3) & 3)
        let hz = Int64(rate)
        switch mode {
        case .celt: return Int((hz << scale) / 400)
        case .hybrid: return Int(hz / (toc & 8 == 0 ? 100 : 50))
        case .silk: return scale == 3 ? Int(hz * 60 / 1000) : Int((hz << scale) / 100)
        }
    }
}

/// Parsed frames and padding are slices of the input, including its original indices.
public struct OpusPacket: Sendable {
    public let header: PacketHeader
    public let frames: [ArraySlice<UInt8>]
    public let padding: ArraySlice<UInt8>
    public let payloadOffset: Int
    public let byteCount: Int

    /// Reads the signalled frame count from the first one or two bytes.
    public static func frameCount<Bytes: Collection>(in bytes: Bytes) throws -> Int where Bytes.Element == UInt8 {
        guard let toc = bytes.first else { throw OpusError.badArgument }
        switch toc & 3 {
        case 0: return 1
        case 3:
            guard let count = bytes.dropFirst().first else { throw OpusError.invalidPacket }
            return Int(count & 63)
        default: return 2
        }
    }

    /// Returns the duration per channel, checking the 120 ms packet limit.
    public static func sampleCount<Bytes: Collection>(in bytes: Bytes, at rate: Int32) throws -> Int where Bytes.Element == UInt8 {
        let frames = try frameCount(in: bytes)
        let samples = frames * PacketHeader(toc: bytes.first!).samplesPerFrame(at: rate)
        guard samples*25 <= Int(rate)*3 else { throw OpusError.invalidPacket }
        return samples
    }

    public init(_ bytes: [UInt8]) throws { try self.init(bytes[...]) }

    public init(_ bytes: ArraySlice<UInt8>, selfDelimited: Bool = false) throws {
        let layout = try OpusPacketLayout(bytes,selfDelimited: selfDelimited)
        header = layout.header
        frames = layout.frames.map { bytes[$0] }
        padding = bytes[layout.padding]
        payloadOffset = layout.payloadOffset
        byteCount = layout.byteCount
    }

    public var hasInBandFEC: Bool {
        guard header.mode != .celt, let first = frames[0].first else { return false }
        let subframes = max(1, header.samplesPerFrame(at: 48000) / 960)
        return first & (1 << (7 - subframes)) != 0 ||
            (header.channels == 2 && first & (1 << (6 - 2 * subframes)) != 0)
    }
}

/// Parse framing without reading the encoded samples. C callers can borrow each payload directly.
@_spi(CCompatibility) public struct OpusPacketLayout {
    public let header: PacketHeader
    public let frames: [Range<Int>]
    public let padding: Range<Int>
    public let payloadOffset: Int
    public let byteCount: Int

    public init<Bytes: RandomAccessCollection>(_ bytes: Bytes, selfDelimited: Bool = false) throws
        where Bytes.Element == UInt8, Bytes.Index == Int {
        guard let toc = bytes.first else { throw OpusError.invalidPacket }
        header = PacketHeader(toc: toc)
        var cursor = bytes.startIndex + 1
        var end = bytes.endIndex
        var count = 1
        var variable = false
        var pad = 0

        func readByte() throws -> Int {
            guard cursor < end else { throw OpusError.invalidPacket }
            defer { cursor += 1 }
            return Int(bytes[cursor])
        }
        func readSize() throws -> Int {
            let first = try readByte()
            return first < 252 ? first : first + 4 * (try readByte())
        }

        switch toc & 3 {
        case 1, 2:
            count = 2
            variable = toc & 3 == 2
        case 3:
            let control = try readByte()
            count = control & 63
            guard count > 0, count * header.samplesPerFrame(at: 48000) <= 5760 else {
                throw OpusError.invalidPacket
            }
            variable = control & 128 != 0
            if control & 64 != 0 {
                var field: Int
                repeat {
                    field = try readByte()
                    let increment = field == 255 ? 254 : field
                    guard increment <= end - cursor else { throw OpusError.invalidPacket }
                    end -= increment
                    pad += increment
                } while field == 255
            }
        default: break
        }

        var sizes: [Int] = []
        if variable {
            for _ in 1..<count { sizes.append(try readSize()) }
        }
        let known = sizes.reduce(0, +)
        let last: Int
        if selfDelimited {
            last = try readSize()
        } else if variable {
            last = end - cursor - known
        } else {
            guard (end - cursor).isMultiple(of: count) else { throw OpusError.invalidPacket }
            last = (end - cursor) / count
        }
        guard (0...1275).contains(last) else { throw OpusError.invalidPacket }
        if variable { sizes.append(last) }
        else { sizes = Array(repeating: last, count: count) }
        guard sizes.reduce(0, +) <= end - cursor else { throw OpusError.invalidPacket }

        payloadOffset = cursor - bytes.startIndex
        frames = sizes.map { size in
            defer { cursor += size }
            return cursor..<cursor + size
        }
        padding = cursor..<cursor + pad
        byteCount = cursor + pad - bytes.startIndex
    }

}
